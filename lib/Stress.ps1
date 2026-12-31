. "$PSScriptRoot/StressHttp.ps1"
. "$PSScriptRoot/StressReport.ps1"

function Start-LinkStress($Link,[ipaddress]$Headset,$Directory,[int[]]$Targets,[int]$StageSeconds,[int]$Port,[bool]$Preview,[int]$HighMs,[switch]$Pair) {
    if ($Preview -and $Headset) { throw 'Choose LAN mode with -Headset or a local -Preview.' }
    $bind = [ipaddress]::Loopback
    if (!$Preview) {
        if (!$Headset -and !$Pair) { throw 'Use -Pair for a QR code, -Headset with its IPv4 address, or -Preview for a PC-only check.' }
        if ($Headset) { Assert-LanPeer $Headset $Link }
        $destination = if ($Pair) { $Link.Gateway } else { $Headset }
        $bind = Get-StressAddress $Link $destination
        if (!$bind) { throw 'Cannot identify the LAN address for this headset.' }
    }
    $null = [IO.Directory]::CreateDirectory($Directory)
    $id = [datetime]::Now.ToString('yyyyMMdd-HHmmss-fff')
    $assets = Join-Path $PSScriptRoot '../stress'
    $dashboard = Get-LinkAssets $assets
    $theme=Get-LinkTheme
    $pcAddress = $bind
    if ($Preview) {
        $nic = (Get-DefaultLink).Nic
        if ($nic) {
            $v4 = $nic.GetIPProperties().UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
            if ($v4) { $pcAddress = $v4.Address }
        }
        $Headset = $pcAddress
    }
    $Seconds = $StageSeconds * $Targets.Count
    $receiverKey=[guid]::NewGuid().ToString('N').Substring(0,10)
    $receiverUrl="http://$($bind):$Port"
    if ($Preview) { $receiverUrl+='/receive' }
    elseif ($Pair) {
        $receiverKey=[guid]::NewGuid().ToString('N').Substring(16)
        $receiverUrl+="/$receiverKey"
    }
    $steamVR = [bool](Get-Process -Name vrserver -ErrorAction SilentlyContinue)
    $s = @{
        SteamVR=$steamVR; Targets=$Targets; StageSeconds=$StageSeconds; Stages=@()
        Pings=[Collections.Generic.List[object]]::new()
        SenderWake='pending'; ReceiverWake='pending'
        ReportPath=Join-Path $Directory "report-$id.html"
        Pin=if ($Pair) { [Security.Cryptography.RandomNumberGenerator]::GetInt32(1000).ToString('D3') }
        Attempts=3
        JoinPage=[IO.File]::ReadAllText("$assets/join.html").Replace('/* @THEME@ */',$theme.Css).Replace('@SWITCH@',$theme.Switch)
        Keypad=$theme.Js + "`n" + [IO.File]::ReadAllText("$assets/join.js")
        ReceiverUrl=$receiverUrl; Pair=[bool]$Pair; Link=$Link
        PcIP=$pcAddress.ToString(); PeerIP=[string]$Headset
        Page=$dashboard.Page
        App=$dashboard.App
        QR=[IO.File]::ReadAllText("$assets/vendor/qrcode.js")
        Scene=[IO.File]::ReadAllText("$assets/scene.js")
        Preview=$Preview; Kind=if ($Preview) { 'Preview' } else { 'LAN' }
        Path=Join-Path $Directory "stress-$id.csv"
        SenderKey=[guid]::NewGuid().ToString('N').Substring(0,10)
        ReceiverKey=$receiverKey
        Target=$Targets[0]; Seconds=$Seconds; Started=$false
        Samples=[Collections.Generic.List[object]]::new()
        Clock=[Diagnostics.Stopwatch]::StartNew()
        Padding=[byte[]]::new(1048576); FillRate=($Targets[0]*125.0); Credit=0.0
    }
    $listeners = [Collections.Generic.List[object]]::new()
    $pending = [Collections.Generic.List[object]]::new()
    $buffer = [byte[]]::new(49152)
    $gatewayPing = $headsetPing = $watch = $null
    $stamp = $null; $nextPing = $printed = 0
    try {
        $addresses = @([ipaddress]::Loopback)
        if (!$Preview) { $addresses += $bind }
        foreach ($address in $addresses) {
            $server = [Net.Sockets.TcpListener]::new($address,$Port)
            $server.Server.ExclusiveAddressUse = $true
            $server.Start(8)
            $listeners.Add($server)
        }
        "$($s.Kind) A/V stress | $($Targets -join ' / ') Mbps | $StageSeconds s each | $Seconds s total. Ctrl+C stops."
        if ($steamVR) { 'SteamVR is running. Exit it normally for an isolated baseline, or continue to test under load.' }
        "1. PC sender  http://127.0.0.1:$Port"
        "2. Receiver   $($s.ReceiverUrl)"
        if ($Preview) { 'PC-only preview. Use two visible windows. This does not test headset Wi-Fi.' }
        elseif ($Pair) { "Scan the QR on the sender or open http://$($bind):$Port and enter $($s.Pin). Use a trusted LAN." }
        else { "Only $Headset may open the receiver. Use a trusted LAN." }
        'Start the sender first. Keep both pages visible. Waiting up to five minutes for playback.'
        if ($VrLauncher) { $VrLauncher.Id=$id; $VrLauncher.Receiver=$s.ReceiverUrl; $VrLauncher.Ready=$true }
        while ($true) {
            if ($VrLauncher.Stop -and !$s.Result) { Close-StressRun $s $false 'Stopped by user.'; break }
            $now = $s.Clock.ElapsedMilliseconds
            if ($s.Result -and $now - $s.Finished -gt 3000) { break }
            if (!$s.Result -and !$s.Started -and $now -gt 300000) { Close-StressRun $s $false 'Pairing timed out before playback.' }
            if ($s.Started -and !$s.Result -and
                ($now-$s.StartMs -gt $Seconds*1000+15000 -or $now-$s.LastSample -gt 15000)) {
                Close-StressRun $s $false (Get-StressInterruption $s)
            }
            foreach ($listener in $listeners) {
                if (!$listener.Pending()) { continue }
                $client = $listener.AcceptTcpClient()
                $remote = $client.Client.RemoteEndPoint.Address
                $expected = if ($client.Client.LocalEndPoint.Address.Equals([ipaddress]::Loopback)) { '127.0.0.1' } else { $s.PeerIP }
                if (($expected -and $remote.ToString() -ne $expected) -or $pending.Count -ge 16) { $client.Dispose(); continue }
                $client.NoDelay = $true
                $client.SendTimeout = $client.ReceiveTimeout = 1000
                $pending.Add(@{Client=$client;Since=$now})
            }
            for ($i=$pending.Count-1; $i -ge 0; $i--) {
                $entry = $pending[$i]
                $client = $entry.Client
                try {
                    if ($now - $entry.Since -gt 5000) { throw 'Idle request' }
                    $request = Receive-StressRequest $client $buffer $s
                    if (!$request) { continue }
                    Invoke-StressRequest $client $request $s
                } catch {
                    Write-Verbose "Request ended at line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"
                    if ($s.Started -and !$s.Log -and !$s.Result) { throw }
                }
                if ($client -ne $s.Fill) { $client.Dispose() }
                $pending.RemoveAt($i)
            }
            if ($s.Started -and !$s.Result) {
                try { Send-StressFill $s } catch { Close-StressRun $s $false (Get-StressInterruption $s 'Load connection closed.') }
                if (!$Preview -and !$watch) {
                    $Headset=[ipaddress]$s.PeerIP
                    $watch = [IO.StreamWriter]::new([IO.File]::Open((Join-Path $Directory "watch-$id.csv"),'CreateNew','Write','Read'))
                    $watch.AutoFlush = $true
                    $watch.WriteLine('Time,Gateway,GatewayMs,Headset,HeadsetMs,HighMs')
                    $gatewayPing = [Net.NetworkInformation.Ping]::new()
                    $headsetPing = [Net.NetworkInformation.Ping]::new()
                    $nextPing = $now
                }
                if ($watch -and $now -ge $nextPing) {
                    if ($stamp) {
                        $gm = Receive-Probe $gt
                        $hm = Receive-Probe $ht
                        $s.Pings.Add(@{Gateway=$gm; Headset=$hm})
                        $watch.WriteLine("$stamp,$($Link.Gateway),$gm,$Headset,$hm,$HighMs")
                    }
                    $stamp = [datetimeoffset]::Now.ToString('o')
                    $gt = Start-Probe $gatewayPing $Link.Gateway
                    $ht = Start-Probe $headsetPing $Headset
                    $nextPing = $now+1000
                }
                if ($printed -lt $s.Samples.Count) {
                    $row = $s.Samples[$printed++]
                    '{0,4} | {1,6:F1} Mbps | {2:F1} ms jitter | {3} lost | {4} frames | audio {5}' -f
                        $printed,(($row.FillBytes+$row.MediaBytes)*0.008/$row.Ms),($row.JitterUs/1000),$row.Lost,$row.Frames,$row.Audio
                }
            }
            [Threading.Thread]::Sleep($(if ($s.Fill) { 4 } else { 15 }))
        }
        $r = $s.Result
        "$($s.Kind) | bandwidth $($r.Bandwidth) | playback $($r.Playback) | $($r.Seconds) s | $($r.Mbps) Mbps total, $($r.MediaMbps) Mbps media | $($r.Frames) frames"
        if ($null -ne $r.Loss) { "RTP loss $($r.Loss)% | jitter p95 $($r.JitterMs) ms" }
        if (!$r.HiddenIntervals) { "Max frame gap $($r.MaxGapMs) ms | $($r.AudioGaps) silent intervals" }
        if ($r.Reasons.Count) { $r.Reasons -join [Environment]::NewLine }
        if ($s.Targets.Count -gt 1) {
            foreach ($stage in $s.Stages) { "$($stage.Target) Mbps | bandwidth $($stage.Bandwidth) | playback $($stage.Playback) | $($stage.Mbps) Mbps received" }
        }
        if ($s.Started) { "Saved $($s.Path)" }
    } finally {
        foreach ($listener in $listeners) { $listener.Stop() }
        foreach ($entry in $pending) { $entry.Client.Dispose() }
        if ($s.Fill) { $s.Fill.Dispose() }
        if ($s.Log) { Close-StressRun $s $false 'PC session stopped early.' }
        if ($watch) {
            if ($stamp) {
                $gm = Receive-Probe $gt
                $hm = Receive-Probe $ht
                $s.Pings.Add(@{Gateway=$gm; Headset=$hm})
                $watch.WriteLine("$stamp,$($Link.Gateway),$gm,$Headset,$hm,$HighMs")
            }
            $watch.Dispose()
            $gatewayPing.Dispose()
            $headsetPing.Dispose()
        }
        if ($s.Result) { Write-StressReport $s }
    }
    "Report $($s.ReportPath)"
}
