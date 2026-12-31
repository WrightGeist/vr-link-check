function New-WiredMonitor($SteamDir,$PimaxDir) {
    if (!('VrLink.Devices' -as [type])) {
        try { Add-Type -Path "$PSScriptRoot/WiredSensors.cs" -ErrorAction Stop }
        catch { Write-Verbose 'Native sensors unavailable. Continuing with logs and PC sensors.' }
    }
    $dirs=if ($PimaxDir) { $PimaxDir } else {
        "$env:APPDATA\pimaxclient\logs"
        "$env:LOCALAPPDATA\Pimax"
        foreach ($sub in 'logs','runtime','runtimelog','PiService','runtime\logs','PiService\logs') {
            "$env:LOCALAPPDATA\Pimax\$sub"
        }
    }
    $s=@{steam=$SteamDir;pimax=@($dirs);sources=@{};devices=@{};retry=0L;poll=0L}
    Read-WiredLogs $s @{} $null -Baseline
    $s
}

function Add-WiredLogEvent($events,$time,$kind,[string]$line) {
    if ($line.Length -gt 4096 -or $line -notmatch '\b(display[ -]?port|dp|usb|hmd|headset|compositor)\b') { return }
    $component=if ($line -match '\b(display[ -]?port|dp)\b') { 'DisplayPort' }
        elseif ($line -match '\busb\b') { 'USB' }
        elseif ($line -match '\bcompositor\b') { 'Compositor' }
        else { 'Headset' }
    $status=if ($line -match '\b(disconnected|disconnecting|lost|unplugged|not (connected|detected|found)|removed)\b') { 'connection lost' }
        elseif ($line -match '\b(connected|reconnected|plugged in|restored)\b') { 'connected' }
        elseif ($line -match '\b(timed out|timeout|failed|failure|crashed)\b') { 'reported a problem' }
    if (!$status) { return }
    # Never copy device IDs, paths or raw log lines into reports.
    $text="$component $status"
    foreach ($e in $events) { if ($e.kind -eq $kind -and $e.text -eq $text) { return } }
    $events.Add(@{t=$time;kind=$kind;text=$text})
}

function Read-WiredLogs($s,$row,$events,[switch]$Baseline) {
    $row.pimaxLogs=0
    $row.steamLogs=0
    foreach ($dir in (@($s.steam)+$s.pimax)) {
        if (!$dir -or ![IO.Directory]::Exists($dir)) { continue }
        $steam=$dir -eq $s.steam
        $kind=if ($steam) { 'SteamVR' } else { 'Pimax' }
        $pattern=if ($steam) { '^vr(server|compositor)\.txt$' } else { '\.(txt|log)$' }
        try {
            $files=([IO.DirectoryInfo]$dir).EnumerateFiles() |
                Where-Object { $_.Name -match $pattern -and !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
                Sort-Object LastWriteTimeUtc -Descending -Top 5
        } catch { continue }
        foreach ($file in $files) {
            $path=$file.FullName
            if (!$s.sources.ContainsKey($path)) {
                $s.sources[$path]=@{created=$file.CreationTimeUtc.Ticks;offset=if ($Baseline) { $file.Length } else { 0L }}
            }
            try {
                foreach ($line in (Read-MonitorTail $s.sources[$path] $file)) {
                    if (!$Baseline) { Add-WiredLogEvent $events $row.t $kind $line }
                }
                if ($steam) { $row.steamLogs++ } else { $row.pimaxLogs++ }
            } catch { continue }
        }
    }
}

function Update-WiredDevices($s,$row,$events,$kind,$current) {
    if ($null -eq $current) { $s.devices.Remove($kind); return }
    $row[$kind]=$current.Length
    if ($s.devices.ContainsKey($kind)) {
        $previous=$s.devices[$kind]
        $removed=@($previous | Where-Object { $_ -notin $current }).Count
        $added=@($current | Where-Object { $_ -notin $previous }).Count
        $name=if ($kind -eq 'USB') { 'USB devices' } else { 'active DisplayPort paths' }
        if ($removed) { $events.Add(@{t=$row.t;kind=$kind;text="PC $name removed · $removed"}) }
        if ($added) { $events.Add(@{t=$row.t;kind=$kind;text="PC $name added · $added"}) }
    }
    $s.devices[$kind]=$current
}

function Update-WiredFrames($s,$now) {
    if ($s.reader -and $now -lt $s.poll) { return }
    try {
        if ($s.reader -and $s.server.HasExited) {
            $s.reader.Dispose()
            $s.reader=$null
        }
        if (!$s.reader) {
            if ($now -lt $s.retry) { return }
            $s.retry=$now+10000
            $s.status='SteamVR offline'
            $s.server=Get-Process vrserver -ErrorAction SilentlyContinue | Select-Object -First 1
            if (!$s.server) { return }
            $s.status='SteamVR timing unavailable'
            $dll=Join-Path (Split-Path -Parent $s.server.Path) 'openvr_api.dll'
            foreach ($path in $s.server.Path,$dll) {
                $signature=Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
                if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '^CN=Valve Corp\.,') { return }
            }
            $s.reader=[VrLink.Compositor]::new($dll)
            $s.status='SteamVR connected'
        }
        $s.reader.Poll()
        $s.poll=$now+350
    } catch {
        if ($s.reader) { $s.reader.Dispose(); $s.reader=$null }
        $s.status='SteamVR timing unavailable'
    }
}

function Read-WiredSample($s,$row,$events) {
    $row.wired=$true
    $row.runtime=$s.status
    if ($s.reader) {
        $f=$s.reader.Take()
        if ($f.Count) {
            $row.frames=$f.Count
            $row.dropped=$f.Dropped
            $row.reprojected=$f.Reprojected
            $row.missing=$f.Missing
            $row.cpuMs=[math]::Round($f.Cpu/$f.Count,2)
            $row.gpuMs=[math]::Round($f.Gpu/$f.Count,2)
            $row.compCpu=[math]::Round($f.CompositorCpu/$f.Count,2)
            $row.compGpu=[math]::Round($f.CompositorGpu/$f.Count,2)
            if ($f.Dropped -or $f.Missing) {
                $events.Add(@{t=$row.t;kind='Timing';text="$($f.Dropped) dropped · $($f.Missing) missing from capture"})
            }
        }
    }
    try { Update-WiredDevices $s $row $events USB ([VrLink.Devices]::Usb()) } catch { $s.devices.Remove('USB') }
    try { Update-WiredDevices $s $row $events DisplayPort ([VrLink.Devices]::DisplayPort()) } catch { $s.devices.Remove('DisplayPort') }
    Read-WiredLogs $s $row $events
}
