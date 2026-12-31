. "$PSScriptRoot/MonitorSensors.ps1"
. "$PSScriptRoot/MonitorSteam.ps1"
. "$PSScriptRoot/Wired.ps1"
. "$PSScriptRoot/StressHttp.ps1"

function Invoke-LocalDashboard($s,[scriptblock]$Handler) {
    # Only accept local, same-origin requests. Reuse the stress server's bounded HTTP parser.
    if ($s.listener.Pending()) {
        $client=$s.listener.AcceptTcpClient()
        if (!$client.Client.RemoteEndPoint.Address.Equals([ipaddress]::Loopback) -or $s.pending.Count -ge 12) {
            $client.Dispose()
        } else {
            $client.SendTimeout=500
            $client.ReceiveTimeout=500
            $s.pending.Add(@{client=$client;since=$s.clock.ElapsedMilliseconds})
        }
    }
    for ($i=$s.pending.Count-1;$i -ge 0;$i--) {
        $entry=$s.pending[$i]
        $client=$entry.client
        try {
            if ($s.clock.ElapsedMilliseconds-$entry.since -gt 3000) { throw 'Idle client' }
            $req=Receive-StressRequest $client $s.buffer $s
            if (!$req) { continue }
            if ($req.Key -cne $s.SenderKey) { throw 'Stale session' }
            & $Handler $s $client $req
        } catch { Write-Verbose "Dashboard request ended at line $($_.InvocationInfo.ScriptLineNumber)" }
        $client.Dispose()
        $s.pending.RemoveAt($i)
    }
}

$MonitorRoutes = {
    param($s,$client,$req)
    switch ($req.Route) {
        'Page' { Send-StressReply $client $s.page 'text/html; charset=utf-8' }
        'GET app' { Send-StressReply $client $s.app 'application/javascript; charset=utf-8' }
        'GET state' {
            $body='['+($s.recent -join ',')+']'
            Send-StressReply $client $body 'application/json'
        }
        'POST mark' {
            $s.marks.Add(@{t=[datetimeoffset]::Now.ToUnixTimeMilliseconds();kind='Mark';text='Manual freeze marker'})
            Send-StressReply $client 'Marked'
        }
        'POST stop' {
            $s.stop=$true
            Send-StressReply $client 'Stopping'
        }
        default { throw 'Unknown route' }
    }
}

function Save-MonitorDashboard($s,$path,$jsonPath) {
    # Stream the recording into a self-contained local copy. Data is HTML-escaped JSON.
    $output=[IO.StreamWriter]::new($path,$false)
    try {
        $output.WriteLine($s.template.Replace('@BASE@','').Replace('@SCRIPT@',''))
        $output.WriteLine('<script id="recording" type="application/json">[')
        $separator=''
        foreach ($line in [IO.File]::ReadLines($jsonPath)) {
            $output.Write($separator)
            $output.WriteLine($line)
            $separator=','
        }
        $output.WriteLine(']</script><script>')
        $output.WriteLine($s.app)
        $output.WriteLine('</script></body></html>')
    } finally { $output.Dispose() }
}

function Start-VrMonitor($Link,[ipaddress]$Headset,$Directory,$LogDir,$Seconds,$HighMs,$Port,[switch]$Wired,$PimaxLogDir) {
    if ($Headset) { Assert-LanPeer $Headset $Link }
    $null=[IO.Directory]::CreateDirectory($Directory)
    $id=[datetime]::Now.ToString('yyyyMMdd-HHmmss-fff')
    $watchPath=Join-Path $Directory "watch-$id.csv"
    $prefix=if ($Wired) { 'wired' } else { 'monitor' }
    $jsonPath=Join-Path $Directory "$prefix-$id.jsonl"
    $reportPath=Join-Path $Directory "$prefix-$id.html"
    $assets=Get-LinkAssets "$PSScriptRoot/../monitor"
    $key=[guid]::NewGuid().ToString('N').Substring(0,10)
    $template=$assets.Page.Replace('@WIRED@',[string][bool]$Wired)
    $s=@{
        template=$template;app=$assets.App
        page=$template.Replace('@BASE@',"<base href='/$key/'>").Replace('@SCRIPT@','<script src="app"></script></body></html>')
        SenderKey=$key;buffer=[byte[]]::new(49152)
        pending=[Collections.Generic.List[object]]::new()
        recent=[Collections.Generic.Queue[string]]::new()
        marks=[Collections.Generic.List[object]]::new()
        listener=[Net.Sockets.TcpListener]::new([ipaddress]::Loopback,$Port)
        clock=[Diagnostics.Stopwatch]::new()
    }
    $hardware=$sensors=$log=$watch=$null
    $gateway=$Link.Gateway
    $gp=[Net.NetworkInformation.Ping]::new()
    $hp=[Net.NetworkInformation.Ping]::new()
    try {
        $s.listener.Server.ExclusiveAddressUse=$true
        $s.listener.Start(8)
        $sensors=Start-MonitorSensors
        if ($Wired) {
            $hardware=New-WiredMonitor $LogDir $PimaxLogDir
            Update-WiredFrames $hardware 0
        }
        $log=[IO.StreamWriter]::new([IO.File]::Open($jsonPath,'CreateNew','Write','Read'))
        $log.AutoFlush=$true
        if (!$Wired) {
            $watch=[IO.StreamWriter]::new([IO.File]::Open($watchPath,'CreateNew','Write','Read'))
            $watch.AutoFlush=$true
            $watch.WriteLine('Time,Gateway,GatewayMs,Headset,HeadsetMs,HighMs')
        }
        $start=[datetimeoffset]::Now
        $steam=@{dir=$LogDir;server=@{};files=@{};start=$start.UtcDateTime;from=$start.ToUnixTimeMilliseconds()}
        "Live VR Monitor   http://127.0.0.1:$Port"
        "Recording $jsonPath"
        "After recording  $reportPath"
        if ($Wired) { 'Wired VR. Play normally. SteamVR timings require an active SteamVR session.' }
        elseif (!$Headset) { 'Gateway only. Use -Headset to include headset latency.' }
        'Use Mark freeze to flag an incident. Stop with Finish or Ctrl+C.'
        if ($VrLauncher) { $VrLauncher.Id=$id; $VrLauncher.Ready=$true }
        $s.clock.Start()
        $due=0L
        while ($true) {
            $now=$s.clock.ElapsedMilliseconds
            $ending=$s.stop -or $VrLauncher.Stop -or ($Seconds -and $now -ge $Seconds*1000)
            if ($ending -and !$Wired) { break }
            if (!$ending -and $now -lt $due) {
                if ($Wired) { Update-WiredFrames $hardware $now }
                Invoke-LocalDashboard $s $MonitorRoutes
                [Threading.Thread]::Sleep(20)
                continue
            }
            $due=[math]::Max(($due+1000),($now+500))
            $at=[datetimeoffset]::Now
            $row=@{t=$at.ToUnixTimeMilliseconds();limit=$HighMs}
            if ($Wired) {
                if ($Seconds) { $row.remaining=[math]::Max(0,[math]::Ceiling($Seconds-$now/1000)) }
                $hardware.poll=0
                Update-WiredFrames $hardware $now
                Read-WiredSample $hardware $row $s.marks
                Read-MonitorSensors $sensors $row
            } else {
                $gt=Start-Probe $gp $gateway
                if ($Headset) { $ht=Start-Probe $hp $Headset }
                Read-MonitorNetwork $sensors $Link.Nic $row $now
                Read-MonitorSensors $sensors $row
                Read-MonitorSteam $steam $row $s.marks
                $row.gateway=Receive-Probe $gt
                $hm=if ($Headset) { Receive-Probe $ht }
                if ($Headset) { $row.headset=$hm }
                $watch.WriteLine("$($at.ToString('o')),$gateway,$($row.gateway),$Headset,$hm,$HighMs")
                foreach ($device in 'gateway','headset') {
                    $ms=$row[$device]
                    if ($null -ne $ms -and ($ms -lt 0 -or $ms -ge $HighMs)) {
                        $label=if ($ms -eq -1) { 'timeout' } elseif ($ms -eq -2) { 'probe error' } else { "$ms ms" }
                        $s.marks.Add(@{t=$row.t;kind='Ping';text="$device $label"})
                    }
                }
            }
            $row.events=$s.marks.ToArray()
            $s.marks.Clear()
            $line=ConvertTo-Json -InputObject $row -Depth 6 -Compress -EscapeHandling EscapeHtml
            $log.WriteLine($line)
            $s.recent.Enqueue($line)
            if ($s.recent.Count -gt 120) { $null=$s.recent.Dequeue() }
            foreach ($event in $row.events) {
                if ($Wired -or $event.kind -in 'Mark','Reset','Ping','Link') {
                    "$([datetimeoffset]::FromUnixTimeMilliseconds($event.t).LocalDateTime.ToString('HH:mm:ss'))  $($event.text)"
                }
            }
            if ($ending) { break }
            Invoke-LocalDashboard $s $MonitorRoutes
        }
    } finally {
        $s.listener.Stop()
        foreach ($item in $s.pending) { $item.client.Dispose() }
        if ($hardware.reader) { $hardware.reader.Dispose() }
        $gp.Dispose(); $hp.Dispose()
        if ($watch) { $watch.Dispose() }
        Stop-MonitorSensors $sensors
        if ($log) {
            try {
                if ($s.marks.Count) {
                    $last=@{t=[datetimeoffset]::Now.ToUnixTimeMilliseconds();events=$s.marks.ToArray();eventOnly=$true}
                    $log.WriteLine((ConvertTo-Json -InputObject $last -Compress -Depth 5 -EscapeHandling EscapeHtml))
                }
            } finally { $log.Dispose() }
            Save-MonitorDashboard $s $reportPath $jsonPath
        }
    }
    "Saved $reportPath"
}
