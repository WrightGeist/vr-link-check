#requires -Version 7.0
$ErrorActionPreference = 'Stop'
foreach ($source in 'SteamLink','Measurements','Analysis','Report','StressMetrics','StressHttp','StressReport','Monitor','Launcher') {
    . "$PSScriptRoot/../lib/$source.ps1"
}
$script:checks = 0
function Assert-Equal($Actual,$Expected,[string]$Label) {
    if ($Actual -ne $Expected) { throw "$Label expected [$Expected], got [$Actual]" }
    $script:checks++
}
$entry=Get-Command "$PSScriptRoot/../vr-link-check.ps1"
$modeParameter=$entry.ParameterSets[0].Parameters | Where-Object Name -eq 'Mode'
Assert-Equal $modeParameter.IsMandatory $false 'launcher does not prompt for a mode'

# The local servers serve only bundled pages and scripts, without extra asset routes.
$theme=Get-LinkTheme
foreach ($view in 'ui','stress','monitor') {
    $bundle=Get-LinkAssets "$PSScriptRoot/../$view"
    Assert-Equal $bundle.Page.Contains($theme.Switch) $true "$view includes the theme switch"
    Assert-Equal $bundle.Page.Contains($theme.Css) $true "$view includes both palettes"
    Assert-Equal $bundle.App.StartsWith($theme.Js) $true "$view loads theme before app code"
}

# Reserve a loopback port without relying on other programs or starting a browser.
$reserved=New-LauncherListener 0 8787
try {
    $busyPort=$reserved.LocalEndpoint.Port
    $fallback=New-LauncherListener $busyPort 8787
    try {
        Assert-Equal $fallback.LocalEndpoint.Address ([ipaddress]::Loopback) 'launcher stays local'
        Assert-Equal ($fallback.LocalEndpoint.Port -notin $busyPort,8787,0) $true 'launcher finds a free port'
    } finally { $fallback.Stop() }
} finally { $reserved.Stop() }

$fixtures = "$PSScriptRoot/fixtures"
$from = [datetime]'2026-12-09 22:00'
$to = $from.AddMinutes(10)
$stream = Read-SteamLink $fixtures $from $to
$events = @(Import-Csv "$fixtures/events.csv" | ForEach-Object {
    [pscustomobject]@{Time=[datetime]$_.Time;Id=[int]$_.Id;Profile=$_.Profile}
})
$windows = @{Events=$events;NetworkSince=$from.AddDays(-2);SystemSince=$from.AddDays(-1)}
$history = Get-LinkHistory $windows
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $temp
$csv = Join-Path $temp 'watch-tests.csv'
$loadCsv = Join-Path $temp 'load-tests.csv'
try {
    $offset = ([datetimeoffset]$from).ToString('zzz')
    (Get-Content "$fixtures/watch-synthetic.csv" -Raw).Trim().Replace('{offset}',$offset) | Set-Content $csv
    $result = @{start=@{timestamp=@{timesecs=([datetimeoffset]$from).ToUnixTimeSeconds()}};intervals=@(
        @{sum=@{start=0;seconds=1;bytes=512}}
        @{sum=@{start=1;seconds=1;bytes=0}}
        @{sum=@{start=2;seconds=0.2;bytes=0}}
    )}
    $zeros = @(Get-ZeroIntervals $result)
    Assert-Equal $zeros.Count 1 'iperf3 interval length'
    @('Time',$zeros[0].ToString('o')) | Set-Content $loadCsv
    $measure = Read-Measurements $temp $from $to
    $liveWriter = [IO.File]::Open($csv,'Open','Write','Read')
    try {
        $live = Read-Measurements $temp $from $to
        Assert-Equal $live.Samples.Count 5 'read watch CSV during an active recording'
    } finally { $liveWriter.Dispose() }
} finally {
    Remove-Item -LiteralPath $csv,$loadCsv -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $temp
}
$adapter = @{Type='Ethernet';Name='NEWBOX';Model='Private Model';DriverDate='11-11-2021'
    Settings=@{'Green Ethernet'='Disabled';'Private Name'='secret'};Gateway='192.0.2.1'}
$groups = @(Get-Dropouts $stream $history $measure $adapter)
Assert-Equal $stream.Files 4 'previous and current readers'
Assert-Equal $stream.Resets.Count 8 'paired markers and half-open window'
Assert-Equal $stream.Inactive.Count 1 'inactive'
Assert-Equal $stream.Starts.Count 1 'initialization'
Assert-Equal $stream.Shapes['vrlink: altered packet loss warning #'] 2 'shape grouping'
Assert-Equal $stream.Shapes['Unusual disconnect code #'] 1 'monitor previous'
Assert-Equal $stream.Shapes['new timeout'] 1 'compositor'
Assert-Equal $stream.Undated 1 'malformed timestamp'
Assert-Equal $measure.Samples.Count 5 'watch CSV'
Assert-Equal $measure.Bad 1 'partial last row'
Assert-Equal $measure.Zeros[0] $from.AddSeconds(1) 'zero timestamp'
Assert-Equal $groups.Count 7 'dropout grouping'
Assert-Equal $groups[0].Resets 2 'rollover pair'
Assert-Equal $groups[0].Duration 0.405 'span'
Assert-Equal $groups[0].Hints 'ClientRxLoss, PingSpike' 'periodic causes including zero filtering'
Assert-Equal $groups[0].Verdict 'PC wired link dropped' 'matching profile interval straddles window'
Assert-Equal $groups[1].Verdict 'Wi-Fi to the headset' 'headset only'
Assert-Equal $groups[2].Verdict 'Not enough evidence' 'SteamVR hint alone'
Assert-Equal $groups[3].Verdict 'Not enough evidence' 'reboot overrides failed pings'
Assert-Equal $history.Drops[1].State 'near reboot' 'exclude from history'
Assert-Equal $groups[4].Verdict 'Router stopped answering' 'gateway only'
Assert-Equal $groups[5].Verdict 'Network looked fine' 'both healthy'
Assert-Equal $groups[5].Hints 'AppSlow' 'app hint'
Assert-Equal $groups[6].Verdict 'Not enough evidence' 'gateway only healthy'
$private = (Format-LinkReport $from $to $stream $history $measure $adapter) -join [Environment]::NewLine
$shared = (Format-LinkReport $from $to $stream $history $measure $adapter -Share) -join [Environment]::NewLine
Assert-Equal ($private.Contains('Fake User')) $true 'ordinary unknown text retained'
Assert-Equal ($shared -match 'Fake User|NEWBOX|secret|Private|192\.0\.2|fe80|beef|aa:bb|Users') $false 'no identifiers'
Assert-Equal ($shared.Contains('Green Ethernet = Disabled')) $true 'safe setting'
Assert-Equal ($shared.Contains('1 counted, 1 near reboot excluded')) $true 'summary exclusion'
Assert-Equal ($shared.Contains('iperf3 zero-throughput')) $true 'zero timeline'
Assert-Equal ($shared.Contains('2  packet loss shape')) $true 'shared shape count'
$windows.SystemSince = $null
Assert-Equal (Get-LinkHistory $windows).Drops[0].State 'system history unavailable' 'no system history'
$probe = @{Time=$from;G=1;H=1;High=50;Pair='A'}
$span = @{Start=$from;End=$from.AddSeconds(3)}
$empty = @{Markers=@();Drops=@()}
Assert-Equal (Get-Verdict $span $empty @($probe) $adapter)[0] 'Not enough evidence' 'partial coverage'
$probe.G = 80
Assert-Equal (Get-Verdict $span $empty @($probe) $adapter)[0] 'Not enough evidence' 'slow gateway'
$probe.G = -1
Assert-Equal (Get-Verdict $span $empty @($probe) $adapter)[0] 'Not enough evidence' 'no NetworkProfile history'
$probe.G = 1
$probe.H = -2
Assert-Equal (Get-Verdict $span $empty @($probe) $adapter)[0] 'Not enough evidence' 'headset probe error'
$probe.H = 85
Assert-Equal (Get-Verdict $span $empty @($probe) $adapter)[0] 'Not enough evidence' 'slow headset'
$boundary = @{Resets=@($from,$from.AddSeconds(3),$from.AddSeconds(4));Starts=@($from.AddSeconds(3.5))}
Assert-Equal @(Group-Resets $boundary).Count 2 'new initialization breaks a cluster'
$fakeLink = @{Gateway=[ipaddress]'192.0.2.1';Nic=([pscustomobject]@{})}
$fakeLink.Nic | Add-Member -MemberType ScriptMethod -Name GetIPProperties -Value {
    @{UnicastAddresses=@(@{Address=[ipaddress]'192.0.2.21'; IPv4Mask=[ipaddress]'255.255.255.0'})}
}
foreach ($unsafe in '192.0.2.1','127.0.0.1','192.0.2.255','198.51.100.6','::1') {
    $accepted = $true
    try { Assert-LanPeer ([ipaddress]$unsafe) $fakeLink } catch { $accepted = $false }
    Assert-Equal $accepted $false "reject $unsafe"
}
$lan = @{Preview=$false; SenderKey='aaaaaaaaaa'; ReceiverKey='bbbbbbbbbb'}
$preview = $lan.Clone()
$preview.Preview = $true
$rootRequest = "GET / HTTP/1.1`r`nHost: example"
$previewRequest = "GET /receive HTTP/1.1`r`nHost: example"
Assert-Equal (Resolve-StressRoute $rootRequest $false $lan).Key $lan.ReceiverKey 'headset opens the LAN root'
Assert-Equal (Resolve-StressRoute $rootRequest $true $lan).Key $lan.SenderKey 'PC opens the loopback root'
Assert-Equal (Resolve-StressRoute $rootRequest $true $preview).Key $preview.SenderKey 'preview sender root'
Assert-Equal (Resolve-StressRoute $previewRequest $true $preview).Key $preview.ReceiverKey 'preview receiver path'
Assert-Equal (Resolve-StressRoute "POST /bbbbbbbbbb/sample HTTP/1.1`r`n" $false $lan).Route 'POST sample' 'session sample route'
foreach ($path in 'GET /receive','GET /state','POST /','POST /start','GET /aaaaaaaaaa/') {
    $rejected = $false
    try { $null = Resolve-StressRoute "$path HTTP/1.1`r`n" $false $lan } catch { $rejected = $_.Exception.Message -eq 'Unknown path' }
    Assert-Equal $rejected $true "reject $path on LAN"
}
$lanClient = @{Client=@{LocalEndPoint=[ipendpoint]::new([ipaddress]'192.0.2.21',8787)}}
foreach ($key in $lan.SenderKey,'dddddddddd') {
    $rejected = $false
    try { Invoke-StressRequest $lanClient @{Key=$key; Route='GET state'} $lan } catch { $rejected = $_.Exception.Message -eq 'Unknown session' }
    Assert-Equal $rejected $true 'LAN receiver rejects sender and stale session keys'
}
$pairing=@{Pair=$true;Preview=$false;Link=$fakeLink;PcIP='192.0.2.21';PeerIP='';ReceiverKey='0123456789abcdef'
    SenderKey=$lan.SenderKey;Clock=@{ElapsedMilliseconds=1000}}
$route=Resolve-StressRoute "GET /0123456789abcdef HTTP/1.1`r`n" $false $pairing
Assert-Equal $route.Route 'Page' 'QR URL opens the receiver'
Assert-Equal $route.Key $pairing.ReceiverKey 'QR URL retains session key'
Assert-Equal (Resolve-StressRoute "POST /0123456789abcdef/pair HTTP/1.1`r`n" $false $pairing).Route 'POST pair' 'scoped pairing route'
Assert-Equal (Resolve-StressRoute $rootRequest $true $pairing).Key $lan.SenderKey 'PC sender remains on loopback'
Assert-Equal ([string](Get-StressAddress $fakeLink $fakeLink.Gateway)) $pairing.PcIP 'QR address uses default gateway subnet'
$join=Resolve-StressRoute $rootRequest $false $pairing
Assert-Equal $join.Route 'JoinPage' 'LAN root opens keypad'
Assert-Equal $join.ContainsKey('Key') $false 'LAN root cannot disclose pairing link'
Assert-Equal (Resolve-StressRoute "POST /join HTTP/1.1`r`n" $false $pairing).Route 'POST join' 'numeric pairing endpoint'
$pinSession=$pairing.Clone()
$pinSession.Pin='007'
$pinSession.Attempts=3
Assert-Equal (Join-StressReceiver $pinSession '192.0.2.50' '7') 'wrong' 'require all three digits'
Assert-Equal (Join-StressReceiver $pinSession '192.0.2.51' '100') 'wrong' 'different address shares budget'
Assert-Equal (Join-StressReceiver $pinSession '192.0.2.51' '001') 'locked' 'lock out after three'
Assert-Equal (Join-StressReceiver $pinSession '192.0.2.51' '007') 'locked' 'locked even on correct code'
Assert-Equal $pinSession.PeerIP '' 'wrong guesses do not bind'
Confirm-StressPeer $pinSession '192.0.2.50' 'POST pair'
Assert-Equal $pinSession.PeerIP '192.0.2.50' 'QR remains available'
$rejected=$false
try { Invoke-StressRequest $lanClient @{Key='0123456789abcdee';Route='Page'} $pairing } catch { $rejected=$_.Exception.Message -eq 'Unknown session' }
Assert-Equal $rejected $true 'reject stale QR link before any peer is selected'
foreach ($unsafe in '192.0.2.1','127.0.0.1','192.0.2.255','198.51.100.6') {
    $rejected=$false
    try { Confirm-StressPeer $pairing $unsafe 'POST pair' } catch { $rejected=$true }
    Assert-Equal $rejected $true "reject QR pairing from $unsafe"
}
Confirm-StressPeer $pairing '192.0.2.50' 'Page'
Assert-Equal $pairing.PeerIP '' 'link previews do not claim the receiver'
foreach ($routeName in 'GET offer','POST answer','POST start','GET fill','POST stop') {
    $rejected=$false
    try { Confirm-StressPeer $pairing '192.0.2.50' $routeName } catch { $rejected=$true }
    Assert-Equal $rejected $true "reject $routeName before pairing"
}
$pairing.Clock.ElapsedMilliseconds=300000
$rejected=$false
try { Confirm-StressPeer $pairing '192.0.2.51' 'POST pair' } catch { $rejected=$true }
Assert-Equal $rejected $true 'unclaimed link expires after five minutes'
$pairing.Clock.ElapsedMilliseconds=2000
Confirm-StressPeer $pairing '192.0.2.51' 'POST pair'
Assert-Equal $pairing.PeerIP '192.0.2.51' 'bind the receiver to its socket address'
& {
    # Exercise actual route dispatch with two simulated endpoints, without LAN traffic.
    function Send-StressReply($Client,$Body,$Type) { $Body }
    $session=$pairing.Clone()
    $session.PeerIP=''
    $session.Attempts=3
    $session.Pin='007'
    $session.Page=(Get-LinkAssets "$PSScriptRoot/../stress").Page
    $session.ReceiverUrl='http://192.0.2.21:8787/0123456789abcdef'
    $session.Targets=@(75)
    $session.Kind='LAN'
    $remote=@{Client=@{LocalEndPoint=[ipendpoint]::new([ipaddress]'192.0.2.21',8787)
                       RemoteEndPoint=[ipendpoint]::new([ipaddress]'192.0.2.51',51110)}}
    $pc=@{Client=@{LocalEndPoint=[ipendpoint]::new([ipaddress]::Loopback,8787)}}
    $senderPage=Invoke-StressRequest $pc @{Key=$session.SenderKey;Route='Page'} $session
    Assert-Equal $senderPage.Contains('<script src="qr">') $true 'sender loads QR encoder'
    Assert-Equal $senderPage.Contains('data-peer=""') $true 'sender starts without a headset IP'
    Assert-Equal $senderPage.Contains('data-pin="007"') $true 'sender displays zero-padded code'
    $pinSession=$session.Clone()
    $path=Invoke-StressRequest $remote @{Route='POST join';Body='007'} $pinSession
    Assert-Equal $path '/0123456789abcdef' 'correct PIN supplies receiver path'
    Assert-Equal $pinSession.PeerIP '192.0.2.51' 'PIN binds socket address'
    Assert-Equal (Join-StressReceiver $pinSession '192.0.2.51' '007') 'locked' 'PIN works once'
    $receiverPage=Invoke-StressRequest $remote $route $session
    Assert-Equal $receiverPage.Contains('data-pin=""') $true 'receiver never gets the PIN'
    Assert-Equal $receiverPage.Contains('data-peer="192.0.2.21"') $true 'receiver uses PC address for media'
    Assert-Equal $receiverPage.Contains('data-pair="True"') $true 'receiver submits pairing request'
    $reply=Invoke-StressRequest $remote @{Key=$session.ReceiverKey;Route='POST pair'} $session
    Assert-Equal $reply 'Paired' 'receiver pairing response'
    $peer=Invoke-StressRequest $pc @{Key=$session.SenderKey;Route='GET peer'} $session
    Assert-Equal $peer '192.0.2.51' 'sender retrieves paired address for media'
}
$pairing.Clock.ElapsedMilliseconds=600000
Confirm-StressPeer $pairing '192.0.2.51' 'POST sample'
foreach ($routeName in 'Page','POST pair','POST sample') {
    $rejected=$false
    try { Confirm-StressPeer $pairing '192.0.2.50' $routeName } catch { $rejected=$true }
    Assert-Equal $rejected $true "deny $routeName from another peer after pairing"
}
$sample = @{Ms=1000;MediaBytes=250000;FillBytes=9125000;Received=990;Lost=10;JitterUs=30000;Frames=60;FrameGapMs=40;Audio=1}
$valid = ConvertTo-StressSample $sample
$pass = Get-StressResult (@($valid)*5) 75 5 $true
Assert-Equal $pass.Bandwidth 'PASS' 'bandwidth at target'
Assert-Equal $pass.Playback 'PASS' 'good A/V stream at loss and jitter limits'
Assert-Equal $pass.Mbps 75 'aggregate bitrate'
Assert-Equal $pass.MediaMbps 2 'media bitrate excludes fill'
Assert-Equal $pass.Loss 1 'packet loss denominator'
Assert-Equal $pass.JitterMs 30 'jitter units'
Assert-Equal (Get-StressResult @() 75 5 $false).Bandwidth 'INCOMPLETE' 'stop before measurements'
Assert-Equal (Get-StressResult @($valid) 75 5 $true).Bandwidth 'INCOMPLETE' 'partial test'
Assert-Equal (Get-StressResult (@($valid)*5) 75 5 $false).Bandwidth 'INCOMPLETE' 'interrupted at finish'
foreach ($case in @{FillBytes=0;Lost=11;JitterUs=31000;Audio=0;FrameGapMs=500;Frames=0;MediaBytes=0}.GetEnumerator()) {
    $badRow=$sample.Clone()
    $badRow[$case.Key]=$case.Value
    $outcome=Get-StressResult (@((ConvertTo-StressSample $badRow))*5) 75 5 $true
    $rateFault = $case.Key -eq 'FillBytes'
    Assert-Equal $outcome.Bandwidth $(if ($rateFault) { 'FAIL' } else { 'PASS' }) "bandwidth with $($case.Key)"
    Assert-Equal $outcome.Playback $(if ($rateFault) { 'PASS' } else { 'FAIL' }) "playback with $($case.Key)"
}
$dormant=$sample.Clone()
$dormant.ReceiverHidden=1
$dormant.Audio=0
$dormant.Frames=0
$dormant.FrameGapMs=12000
$sleepRow=ConvertTo-StressSample $dormant
$hiddenGrade=Get-StressResult (@($sleepRow)*5) 75 5 $true
Assert-Equal $hiddenGrade.Bandwidth 'PASS' 'hidden browser still receives traffic'
Assert-Equal $hiddenGrade.Playback 'INCONCLUSIVE' 'no playback verdict during sleep'
$quiet = $sample.Clone()
$quiet.Lost=0
$clearRow=ConvertTo-StressSample $quiet
$quiet.ReceiverHidden=1
$flaggedRow=ConvertTo-StressSample $quiet
$visibilitySteps = @(foreach ($rate in 50,100,150,200,250) {
    $samples=@($clearRow)*15
    if ($rate -eq 50) { $samples[0]=$flaggedRow }
    $step=Get-StressResult $samples $rate 15 $true
    $step | Add-Member NoteProperty Target $rate
    $step
})
$info=Get-PlaybackVisibility $visibilitySteps $false
Assert-Equal $visibilitySteps[0].Playback 'INCONCLUSIVE' 'flagged playback stays unverified even when frames arrive'
Assert-Equal ($info.Explanation.Contains('1 of 75 samples (50 Mbps, sample 1)')) $true 'locate a single affected sample in a sweep'
Assert-Equal ($info.Evidence.Contains('every sample')) $true 'detected audio and frames throughout the sweep'
Assert-Equal ($info.Evidence.Contains('No media packet loss')) $true 'zero measured loss'
Assert-Equal ($info.Retry.Contains('50 Mbps')) $true 'suggest just the affected speed'
Assert-Equal (Get-PlaybackVisibility @($pass) $false) $null 'no visibility warning for clean samples'
Assert-Equal (Get-StressResult @($sleepRow) 75 5 $true).Playback 'INCOMPLETE' 'sample loss takes precedence'
$dormant.FillBytes=0
Assert-Equal (Get-StressResult (@((ConvertTo-StressSample $dormant))*5) 75 5 $true).Bandwidth 'FAIL' 'hidden receiver cannot hide low load'
$visibleFault=$sample.Clone()
$visibleFault.Audio=0
$mixed=@($sleepRow,$sleepRow,$valid,$valid,(ConvertTo-StressSample $visibleFault))
Assert-Equal (Get-StressResult $mixed 75 5 $true).Playback 'FAIL' 'visible audio loss survives a later hidden interval'
foreach ($invalid in -1,'1',2,$null) {
    $badRow=$sample.Clone()
    $badRow.Audio=$invalid
    $rejected=$false
    try { $null=ConvertTo-StressSample $badRow } catch { $rejected=$true }
    Assert-Equal $rejected $true 'reject malformed audio readings'
}
$stressDir=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null=New-Item -ItemType Directory -Path $stressDir
$stressPath=Join-Path $stressDir 'stress-fixture.csv'
$session=@{Kind='Preview';Target=75;Seconds=5;Targets=@(75);StageSeconds=5;Stages=@();Samples=[Collections.Generic.List[object]]::new()
    Clock=[Diagnostics.Stopwatch]::StartNew();Log=[IO.StreamWriter]::new($stressPath)}
try {
    $session.Log.WriteLine($StressColumns)
    # A delayed wake notification must not contaminate the measured interval.
    $session.ReceiverWake='hidden'
    for ($i=0; $i -lt 5; $i++) { Write-StressSample $session $valid }
    Assert-Equal $session.Samples[0].ReceiverHidden 0 'the receiver sample takes precedence over stale wake status'
    $session.ReceiverWake='visible'
    Close-StressRun $session $true
    $testFrom=[datetime]::Now.AddMinutes(-2)
    $testTo=[datetime]::Now.AddMinutes(2)
    $measured=Read-Measurements $stressDir $testFrom $testTo
    Assert-Equal $measured.Stress.Count 6 'five loss rows and one result'
    Assert-Equal ($measured.Stress[-1].Text.Contains('Preview stress 75 Mbps | bandwidth PASS | playback PASS')) $true 'round-trip stress CSV'
    $text=(Format-LinkReport $testFrom $testTo $stream $history $measured $adapter -Share) -join ' '
    Assert-Equal ($text.Contains('Preview stress 75 Mbps | bandwidth PASS | playback PASS')) $true 'stress in shared report'
    $session.Stages=@()
    $session.Result=$null
    $session.Samples.Clear()
    $session.Log=[IO.StreamWriter]::new($stressPath)
    $session.Log.WriteLine($StressColumns)
    1..5 | ForEach-Object { Write-StressSample $session $sleepRow }
    Close-StressRun $session $true
    Assert-Equal (($session.Result.Reasons -join ' ').Contains('separate windows')) $true 'preview guidance uses PC windows'
    $reloaded = @(Read-StressTimeline $stressDir $testFrom $testTo)
    Assert-Equal ($reloaded[-1].Text -match 'bandwidth PASS . playback INCONCLUSIVE') $true 'visibility round trip'
    $raw = Import-Csv $stressPath
    Assert-Equal $raw[-1].Playback 'INCONCLUSIVE' 'stored playback verdict'
    Assert-Equal $raw[-1].Bandwidth 'PASS' 'stored bandwidth verdict'
    $selected = Join-Path $stressDir 'stress-20261227-104312-333.csv'
    Copy-Item -LiteralPath $stressPath -Destination $selected
    try {
        $entries = @(Get-LinkSessions $stressDir)
        Assert-Equal $entries.Count 1 'list only named recordings'
        Assert-Equal $entries[0].title 'PC preview' 'identify previews'
        Assert-Equal $entries[0].id '20261227-104312-333' 'recording ID'
        $steps = @(Read-StressTimeline $stressDir $testFrom $testTo $selected)
        Assert-Equal $steps.Count 1 'only read the selected recording'
        Assert-Equal $steps[0].Target 75 'launcher target'
        Assert-Equal $steps[0].Playback 'INCONCLUSIVE' 'explain unverified playback'
        $info=Get-PlaybackVisibility $steps $true
        Assert-Equal ($info.Evidence.Contains('0 of 5 samples')) $true 'no fabricated media detection after reload'
        Assert-Equal ($info.Evidence.Contains('No media packet loss')) $false 'avoid claiming zero loss when packets were lost'
        Assert-Equal $steps[0].Bandwidth 'PASS' 'independent speed rating'
        Add-Content -LiteralPath $selected -Value (Get-Content -LiteralPath $stressPath -TotalCount 2)[1]
        $steps = @(Read-StressTimeline $stressDir $testFrom $testTo $selected)
        Assert-Equal $steps.Count 2 'show an unfinished step after a graded one'
        Assert-Equal $steps[1].Bandwidth 'INCOMPLETE' 'avoid passing a partial recording'
    } finally { Remove-Item -LiteralPath $selected }
    foreach ($option in @(@{mode='bad'},@{mode='fixed';speed=251L},@{mode='fixed';speed=75L;duration=9L})) {
        $rejected=$false
        try { Start-LauncherTest @{} $option } catch { $rejected=$_.Exception.Message -match 'Choose|Select' }
        Assert-Equal $rejected $true 'reject invalid launcher options'
    }
    Add-Content -LiteralPath $stressPath -Value 'malformed'
    (Get-Content -LiteralPath $stressPath -Raw).Replace('Preview','PrivateSecret') | Set-Content -LiteralPath $stressPath
    $invalidResult = @(Read-StressTimeline $stressDir $testFrom $testTo)
    Assert-Equal $invalidResult[0].Text 'Warning | unreadable or malformed stress file' 'suppress untrusted stress text'
} finally {
    if ($session.Log) { $session.Log.Dispose() }
    Remove-Item -LiteralPath $stressPath
    Remove-Item -LiteralPath $stressDir
}
$probes = [Collections.Generic.List[object]]::new()
1..3 | ForEach-Object { $probes.Add(@{Gateway=1; Headset=8}) }
$interruption = @{Pings=$probes; ReceiverWake='frozen'}
Assert-Equal ((Get-StressInterruption $interruption) -match 'frozen') $true 'receiver suspension evidence'
$interruption.ReceiverWake='active'
Assert-Equal ((Get-StressInterruption $interruption) -match 'answered') $true 'recent healthy replies'
$probes[1].Headset=-1
Assert-Equal ((Get-StressInterruption $interruption) -match 'Sleep or link loss') $true 'ambiguous headset silence'
$probes[2].Gateway=-1
Assert-Equal ((Get-StressInterruption $interruption) -match 'gateway timeout') $true 'gateway timeout evidence'
Assert-Equal ((Get-StressPingSummary $probes 'Headset') -match '8 ms p95 .*1 timeouts') $true 'probe summary excludes timeouts'
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $dir
$csv = Join-Path $dir 'stress-sweep.csv'
$html = Join-Path $dir 'report.html'
try {
    $sweepSession = @{
        Kind='LAN';Target=50;Seconds=10;Targets=@(50,100);StageSeconds=5;Stages=@()
        Samples=[Collections.Generic.List[object]]::new();Clock=[Diagnostics.Stopwatch]::StartNew()
        Log=[IO.StreamWriter]::new($csv);Pings=$probes;ReportPath=$html;SteamVR=$true
    }
    $sweepSession.Log.WriteLine($StressColumns)
    # 75 Mbps throughout would pass on average, but must fail the 100 Mbps step.
    1..5 | ForEach-Object { Write-StressSample $sweepSession $valid }
    Assert-Equal $sweepSession.Target 100 'target advances after five readings'
    1..5 | ForEach-Object { Write-StressSample $sweepSession $valid }
    Close-StressRun $sweepSession $true
    Assert-Equal $sweepSession.Result.Bandwidth 'FAIL' 'sweep uses per-step grades'
    Assert-Equal $sweepSession.Stages[0].Bandwidth 'PASS' 'lower load passes'
    Assert-Equal $sweepSession.Stages[1].Bandwidth 'FAIL' 'higher load fails'
    Assert-Equal $sweepSession.Result.Playback 'PASS' 'low aggregate rate does not fail playback'
    $timeline = @(Read-StressTimeline $dir $testFrom $testTo)
    Assert-Equal ($timeline[5].Text -match '50 Mbps . bandwidth PASS') $true 'first step in timeline'
    Assert-Equal ($timeline[-1].Text -match '100 Mbps . bandwidth FAIL') $true 'second step in timeline'
    Write-StressReport $sweepSession
    $rendered = Get-Content $html -Raw
    Assert-Equal ($rendered -match 'Highest passing bandwidth . 50 Mbps') $true 'report identifies best step'
    Assert-Equal ($rendered -match 'SteamVR was running') $true 'baseline warning'
    Assert-Equal ($rendered -match 'Gateway . 1 ms p95') $true 'gateway summary'
    $sweepSession.Stages=@()
    $sweepSession.Result=$null
    $sweepSession.Target=50
    $sweepSession.Samples.Clear()
    $sweepSession.Log=[IO.StreamWriter]::new($csv)
    $sweepSession.Log.WriteLine($StressColumns)
    1..5 | ForEach-Object { Write-StressSample $sweepSession $valid }
    Close-StressRun $sweepSession $false 'Receiver page was hidden.'
    Write-StressReport $sweepSession
    $savedPage=[IO.File]::ReadAllText($html)
    Assert-Equal $savedPage.Contains($theme.Switch) $true 'offline stress report includes theme switch'
    Assert-Equal $savedPage.Contains($theme.Js) $true 'offline stress report embeds theme behavior'
    Assert-Equal $sweepSession.Result.Bandwidth 'INCOMPLETE' 'interrupted at step boundary'
    Assert-Equal $sweepSession.Stages[0].Bandwidth 'PASS' 'completed step preserved'
    Assert-Equal ((Get-Content $html -Raw) -match 'Receiver page was hidden') $true 'interruption note saved'
} finally {
    if ($sweepSession.Log) { $sweepSession.Log.Dispose() }
    Remove-Item -LiteralPath $csv,$html -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $dir
}
# Replay Steam Link samples without starting SteamVR, invoking a GPU tool or sending probes.
$monitorTemp=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null=New-Item -ItemType Directory -Path $monitorTemp
$serverFile=Join-Path $monitorTemp 'vrserver.txt'
$frameFile=Join-Path $monitorTemp 'vrlink_aftm_test.csv'
try {
    $state=@{dir=$monitorTemp;server=@{};files=@{};start=[datetime]::MinValue;from=([datetimeoffset]$from).ToUnixTimeMilliseconds()}
    $incidents=[Collections.Generic.List[object]]::new()
    $row=@{}
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $row.logs 'Waiting' 'monitor starts before SteamVR'
    $prefix='Wed Dec 09 2026 22:00:01.000 [Info] - vrlink: '
    [IO.File]::WriteAllLines($serverFile,[string[]]@(
        'Wed Dec 09 2026 21:59:59.000 [Info] - vrlink: Connection inactive'
        ($prefix+'Timed out waiting for another accepted video packet')
        ($prefix+'HandleUnrecoverableError')
        ($prefix+'[ProblemAttribution] 1079 frames, outcomes: NotDisplayed 3')
        ($prefix+'[ProblemAttribution] causes: NetworkSlow 5 UnknownSecret 42')
    ))
    $at=($state.from+1000)*1000
    [IO.File]::WriteAllLines($frameFile,[string[]]@(
        'Present ID,WGP Release (realtime),Encode Start,Encode End,Decode Start,Decode End'
        "1,$at,100,3100,0,0"
        "2,$($at+13889),300,3300,6000,11000"
    ))
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $row.logs 'Linked' 'detect log after start'
    Assert-Equal $incidents.Count 3 'skip old events and merge complementary reset markers'
    Assert-Equal $incidents[0].kind 'Reset' 'reset timeline event'
    Assert-Equal $incidents[1].missed 3 'display outcome count'
    Assert-Equal $incidents[2].text 'NetworkSlow 5' 'restrict hint names'
    Assert-Equal $row.timing[0].spacing 13889 'release interval microseconds'
    Assert-Equal $row.timing[0].encode 6000 'two encode samples'
    Assert-Equal $row.timing[0].decoded 1 'exclude missing timestamps'
    Assert-Equal $row.timing[0].decode 5000 'decode duration'
    [IO.File]::AppendAllText($serverFile,$prefix+'Connection in')
    $row=@{}
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $row.timing.Count 0 'frame file read incrementally'
    Assert-Equal $incidents.Count 3 'do not read partial line'
    [IO.File]::AppendAllText($serverFile,'active'+[Environment]::NewLine)
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $incidents.Count 4 'finish split log message'
    [IO.File]::WriteAllLines($serverFile,[string[]]@($prefix+'SVLDataLinkTransferUDP::Init'))
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $incidents.Count 5 'reopen truncated log'
    [IO.File]::WriteAllLines($serverFile,[string[]]@($prefix.Replace('22:00:01','22:00:02')+'SVLDataLinkTransferUDP::Init'))
    Read-MonitorSteam $state $row $incidents
    Assert-Equal $incidents.Count 6 'same-length log replacement'
    $wired=New-WiredMonitor $null $monitorTemp
    $ev=[Collections.Generic.List[object]]::new()
    $sample=@{t=12345}
    Read-WiredLogs $wired $sample $ev
    Assert-Equal $ev.Count 0 'ignore existing runtime logs'
    [IO.File]::AppendAllText($serverFile,"HMD disconnected private-id`nDP connected`nUSB disconnected`n")
    Read-WiredLogs $wired $sample $ev
    Assert-Equal $ev.Count 3 'read fresh Pimax events'
    Assert-Equal $ev[0].kind 'Pimax' 'vendor log label'
    Assert-Equal $ev[0].text 'Headset connection lost' 'omit raw log data'
    Assert-Equal $ev[1].text 'DisplayPort connected' 'recognize DP'
    Read-WiredLogs $wired $sample $ev
    Assert-Equal $ev.Count 3 'no repeated log events'
    Update-WiredDevices $wired $sample $ev USB @('one','two')
    Update-WiredDevices $wired $sample $ev USB @('one','three')
    Assert-Equal $ev.Count 5 'detect device swap even at same count'
    Update-WiredDevices $wired $sample $ev USB $null
    Update-WiredDevices $wired $sample $ev USB @('one')
    Assert-Equal $ev.Count 5 'missing sensor does not imply disconnect'
    $frames=[VrLink.Frames]::new()
    $timing=[VrLink.Timing]@{Index=1;Flags=4;Dropped=2;FrameReady=6;PosesReady=1;CompositorCpu=1;Gpu=3}
    $frames.Add($timing)
    $frames.Add($timing)
    Assert-Equal $frames.Count 1 'overlapping polls counted once'
    Assert-Equal $frames.Reprojected 0 'async enabled alone does not count'
    Assert-Equal $frames.Cpu 6 'CPU estimate includes compositor'
    Assert-Equal $frames.Dropped 2 'dropped counts'
    $frames=$frames.Next()
    $frames.Add($timing)
    $timing.Index=4
    $timing.Presents=2
    $frames.Add($timing)
    Assert-Equal $frames.Count 1 'frame index persists across samples'
    Assert-Equal $frames.Missing 2 'report gaps separately'
    Assert-Equal $frames.Reprojected 1 'multiple presents'
    $fake=[pscustomobject]@{BytesSent=2000000;BytesReceived=1500000}
    $fake | Add-Member ScriptMethod GetIPStatistics { $this }
    $net=@{Tick=0;Stats=@{BytesSent=1000000;BytesReceived=1000000}}
    Read-MonitorNetwork $net $fake $row 1000
    Assert-Equal $row.tx 8 'adapter send rate Mbps'
    Assert-Equal $row.rx 4 'adapter receive rate Mbps'
    $sensor=@{Cpu=@();Pending=[Threading.Tasks.Task]::FromResult('14, 2, 45.5, 1024, 16384')
        Process=@{StandardOutput=[IO.StringReader]::new('')}}
    $row=@{t=5000}
    Read-MonitorSensors $sensor $row
    Assert-Equal $row.temp 45.5 'GPU temperature'
    Assert-Equal $row.encoder 2 'encoder reading'
    $row=@{t=8000}
    Read-MonitorSensors $sensor $row
    Assert-Equal $row.ContainsKey('gpu') $false 'expire stale GPU readings'
} finally {
    Remove-Item -LiteralPath $serverFile,$frameFile -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $monitorTemp
}
"PASS $script:checks checks"
