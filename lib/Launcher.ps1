. "$PSScriptRoot/Monitor.ps1"

function Get-LinkSessions($directory) {
    foreach ($file in ([IO.DirectoryInfo]$directory).EnumerateFiles()) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($file.Name -cnotmatch '^(stress|monitor|wired)-(\d{8}-\d{6}-\d{3})\.(csv|jsonl)$') { continue }
        $type=$Matches[1]; $id=$Matches[2]
        if (($type -ne 'stress') -ne ($file.Extension -eq '.jsonl')) { continue }
        $prefix=if ($type -eq 'stress') { 'report' } else { $type }
        $done=[IO.File]::Exists((Join-Path $directory "$prefix-$id.html"))
        $title=if ($type -eq 'wired') { 'Wired VR' } else { 'Game monitoring' }
        if ($type -eq 'stress') {
            $title='Connection test'
            try {
                $r=[IO.StreamReader]::new([IO.File]::Open($file.FullName,'Open','Read','ReadWrite'))
                try {
                    $null=$r.ReadLine()
                    $line=$r.ReadLine()
                    if ($line -match ',Preview,') { $title='PC preview' }
                    elseif ($line -match ',LAN,(\d+),') { $title="Headset test" }
                } finally { $r.Dispose() }
            } catch { continue }
        }
        @{id=$id;type=$type;title=$title;done=$done}
    }
}

function Get-LastHeadset($directory) {
    # Offer a previous watch address, including one learned during pairing.
    $files=([IO.DirectoryInfo]$directory).EnumerateFiles('watch-*.csv') | Sort-Object Name -Descending | Select-Object -First 10
    foreach ($f in $files) {
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        try {
            $r=[IO.StreamReader]::new([IO.File]::Open($f.FullName,'Open','Read','ReadWrite'))
            try {
                $null=$r.ReadLine()
                $address=$r.ReadLine().Split(',')[3]
                if ($address -match '^\d{1,3}(\.\d{1,3}){3}$') { return $address }
            } finally { $r.Dispose() }
        } catch { continue }
    }
}

function Start-LauncherTest($s,$inputData) {
    if ($s.worker) { throw 'A session is already running.' }
    $params=@{DataDir=$s.directory; Port=$s.testPort; Mode='stress'}
    $mode=$inputData.mode
    if ($mode -isnot [string]) { throw 'Choose a test.' }
    switch -CaseSensitive ($mode) {
        'quick' { $params.Sweep=$true; $params.Seconds=15 }
        'sweep' { $params.Sweep=$true; $params.Seconds=120 }
        'preview' { $params.Preview=$true; $params.Seconds=15; $params.Mbps=75 }
        'fixed' {
            if ($inputData.speed -isnot [long] -or $inputData.speed -lt 5 -or $inputData.speed -gt 250) { throw 'Choose a speed from 5 to 250 Mbps.' }
            if ($inputData.duration -isnot [long] -or $inputData.duration -notin 60,180,300,600) { throw 'Select a test duration.' }
            $params.Mbps=[int]$inputData.speed
            $params.Seconds=[int]$inputData.duration
        }
        'monitor' { $params.Mode='monitor' }
        'wired' {
            $params.Mode='wired'
            if ($null -ne $inputData.duration) {
                if ($inputData.duration -isnot [long] -or $inputData.duration -notin 0,60,300,600,1800) { throw 'Choose a recording duration.' }
                $params.Seconds=[int]$inputData.duration
            }
        }
        default { throw 'Choose a test from the list.' }
    }
    if (!$params.Preview -and $mode -ne 'wired') {
        $link=Get-DefaultLink
        if (!$link) { throw 'No default network found. Check the PC connection and try again.' }
        $ip=$inputData.address
        if ($inputData.pair -is [bool] -and $inputData.pair -and $mode -ne 'monitor' -and !$ip) {
            $params.Pair=$true
        } elseif ($ip -or $mode -ne 'monitor') {
            $addr=$null
            if ($ip -isnot [string] -or $ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or
                ![ipaddress]::TryParse($ip,[ref]$addr) -or $addr.ToString() -ne $ip) {
                throw 'Enter the four numbers in the headset''s Wi-Fi address, separated by dots.'
            }
            try { Assert-LanPeer $addr $link }
            catch {
                if ($_.Exception.Message -match 'this PC') { throw 'That address belongs to this PC. Use the address shown in the headset.' }
                throw 'Use the headset''s IPv4 address. Check that the PC and headset are on the same local network.'
            }
            $params.Headset=$addr
        }
    }
    $s.control=[hashtable]::Synchronized(@{Port=$s.port;Ready=$false;Stop=$false;Mode=$mode})
    $space=[runspacefactory]::CreateRunspace()
    $job=[powershell]::Create()
    try {
        $space.Open()
        $space.SessionStateProxy.SetVariable('VrLauncher',$s.control)
        $job.Runspace=$space
        $null=$job.AddCommand((Join-Path $PSScriptRoot '../vr-link-check.ps1')).AddParameters($params).AddCommand('Out-Null')
        $s.handle=$job.BeginInvoke()
        $s.worker=$job
        $s.space=$space
        $s.error=$null
        $s.finished=$null
    } catch {
        $job.Dispose(); $space.Dispose()
        throw 'The test could not start. Close other sessions and try again.'
    }
}

function Complete-LauncherTest($s) {
    if (!$s.worker -or !$s.handle.IsCompleted) { return }
    try {
        $null=$s.worker.EndInvoke($s.handle)
        $s.finished=$s.control.Id
    } catch {
        $s.error=if ($_.Exception.ToString() -match 'SocketException|address already in use|Only one usage') {
            "Port $($s.testPort) is busy. Finish the other session before starting this test."
        } else { 'The test stopped unexpectedly. Check the network and make sure you can save files in the data folder.' }
    } finally {
        $s.worker.Dispose(); $s.space.Dispose(); $s.worker=$null
        $s.lastSeen=$s.clock.ElapsedMilliseconds
    }
}

$LauncherRoutes={
    param($s,$client,$req)
    $s.lastSeen=$s.clock.ElapsedMilliseconds
    try {
        switch ($req.Route) {
            'Page' { Send-StressReply $client $s.page 'text/html; charset=utf-8' -FramePort $s.testPort; return }
            'GET app' { Send-StressReply $client $s.app 'application/javascript; charset=utf-8'; return }
            'GET state' {
                $result=@{running=[bool]$s.worker;ready=[bool]$s.worker -and $s.control.Ready;mode=$s.control.Mode
                    receiver=$s.control.Receiver;note=$s.control.Note;finished=$s.finished;failure=$s.error;port=$s.testPort}
            }
            'GET home' {
                $endpoints=[Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
                $result=@{history=@(Get-LinkSessions $s.directory | Sort-Object { $_.id } -Descending)
                    address=Get-LastHeadset $s.directory;steam=[bool](Get-Process vrserver -ErrorAction SilentlyContinue)
                    busy=(!$s.worker -and $s.testPort -in $endpoints.Port);port=$s.testPort}
            }
            'POST start' {
                $opts=ConvertFrom-Json -InputObject $req.Body -AsHashtable -Depth 3
                Start-LauncherTest $s $opts
                $result=@{ok=$true}
            }
            'POST stop' {
                if ($s.worker) { $s.control.Stop=$true }
                $result=@{ok=$true}
            }
            'POST open' {
                $entry=Get-LinkSessions $s.directory | Where-Object id -ceq $req.Body | Select-Object -First 1
                if (!$entry) { throw 'No recording found. Refresh the results and try again.' }
                $id=$entry.id
                if ($entry.type -eq 'stress') {
                    $path=Join-Path $s.directory "stress-$id.csv"
                    $steps=@(Read-StressTimeline $s.directory ([datetime]::MinValue) ([datetime]::MaxValue) $path)
                    $result=@{steps=$steps; visibility=Get-PlaybackVisibility $steps ($steps.Kind -contains 'Preview')}
                } else {
                    $path=Join-Path $s.directory "$($entry.type)-$id.jsonl"
                    $reader=[IO.StreamReader]::new([IO.File]::Open($path,'Open','Read','ReadWrite'))
                    try {
                        if ($reader.BaseStream.Length -gt 60MB) { throw 'Recording too large for this view. Open the saved dashboard in the data folder.' }
                        $client.SendTimeout=4000
                        Send-StressReply $client ($reader.ReadToEnd()) 'text/plain; charset=utf-8'
                        return
                    } finally { $reader.Dispose() }
                }
            }
            'POST folder' {
                Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('"'+$s.directory+'"')
                $result=@{ok=$true}
            }
            'POST quit' {
                if ($s.worker) { throw 'Finish your current test first.' }
                $s.stop=$true
                $result=@{ok=$true}
            }
            default { throw 'Unknown action.' }
        }
    } catch {
        $result=@{error=if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.FullyQualifiedErrorId -eq $_.Exception.Message) {
            $_.Exception.Message
        } else { 'Unable to complete that request. Check the session and try again.' }}
    }
    Send-StressReply $client (ConvertTo-Json -InputObject $result -Depth 6 -Compress) 'application/json'
}

function New-LauncherListener([int]$UiPort,[int]$TestPort) {
    # Let Windows assign a free loopback port if the preferred one is taken.
    foreach ($port in $UiPort,0) {
        if ($port -eq $TestPort) { continue }
        $listener=[Net.Sockets.TcpListener]::new([ipaddress]::Loopback,$port)
        $listener.Server.ExclusiveAddressUse=$true
        try {
            $listener.Start(8)
            if ($listener.LocalEndpoint.Port -eq $TestPort) {
                $listener.Stop()
                continue
            }
            return $listener
        } catch [Net.Sockets.SocketException] {
            $listener.Stop()
            if (!$port) { throw }
        }
    }
    throw 'Could not find a free launcher port. Try again.'
}

function Start-LinkLauncher($Directory,[int]$TestPort,[int]$UiPort=8788,[switch]$NoBrowser) {
    $null=[IO.Directory]::CreateDirectory($Directory)
    $key=[guid]::NewGuid().ToString('N').Substring(0,10)
    $assets=Get-LinkAssets "$PSScriptRoot/../ui"
    $s=@{testPort=$TestPort;directory=$Directory;SenderKey=$key
        clock=[Diagnostics.Stopwatch]::StartNew();lastSeen=0
        pending=[Collections.Generic.List[object]]::new();buffer=[byte[]]::new(49152)
        page=$assets.Page.Replace('@KEY@',$key)
        app=$assets.App
    }
    $s.listener=New-LauncherListener $UiPort $TestPort
    try {
        $s.port=$s.listener.LocalEndpoint.Port
        $url="http://127.0.0.1:$($s.port)"
        "VR Link Check   $url"
        'Keep this window open. Use Exit in the browser when finished.'
        if (!$NoBrowser) {
            try { Start-Process -FilePath $url } catch { "Open $url in your browser." }
        }
        while (!$s.stop) {
            Complete-LauncherTest $s
            if (!$s.worker -and $s.clock.ElapsedMilliseconds-$s.lastSeen -gt 300000) { break }
            Invoke-LocalDashboard $s $LauncherRoutes
            [Threading.Thread]::Sleep(15)
        }
    } finally {
        $s.listener.Stop()
        foreach ($entry in $s.pending) { $entry.client.Dispose() }
        if ($s.worker) {
            $s.control.Stop=$true
            if (!$s.handle.AsyncWaitHandle.WaitOne(5000)) { $s.worker.Stop() }
            Complete-LauncherTest $s
        }
    }
}
