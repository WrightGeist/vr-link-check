function Assert-LanPeer([ipaddress]$Address, $Link) {
    if ($Address.AddressFamily -ne 'InterNetwork' -or [ipaddress]::IsLoopback($Address) -or
        $Address.Equals($Link.Gateway) -or $Address.GetAddressBytes()[0] -ge 224) {
        throw 'Use a separate IPv4 device on the gateway LAN.'
    }
    $local = foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        foreach ($u in $nic.GetIPProperties().UnicastAddresses) { $u.Address.ToString() }
    }
    if ($Address.ToString() -in $local) { throw 'That is an address of this PC.' }
    $peer = $Address.GetAddressBytes()
    foreach ($u in $Link.Nic.GetIPProperties().UnicastAddresses) {
        if ($u.Address.AddressFamily -ne 'InterNetwork') { continue }
        $mask = $u.IPv4Mask.GetAddressBytes()
        $own = $u.Address.GetAddressBytes()
        $same = $true
        $network = $broadcast = $true
        for ($i = 0; $i -lt 4; $i++) {
            if (($own[$i] -band $mask[$i]) -ne ($peer[$i] -band $mask[$i])) { $same = $false }
            if (($peer[$i] -bor $mask[$i]) -ne 255) { $broadcast = $false }
            if (($peer[$i] -band (255 - $mask[$i])) -ne 0) { $network = $false }
        }
        if ($same -and !$network -and !$broadcast) { return }
    }
    throw 'Expected a unicast IPv4 address on the same subnet as the default adapter.'
}

function Start-Probe($Ping, [ipaddress]$Target) {
    try { return $Ping.SendPingAsync($Target,400) } catch { return $null }
}

function Receive-Probe($Task) {
    if (!$Task) { return -2 }
    try {
        $reply = $Task.GetAwaiter().GetResult()
        if ($reply.Status -eq 'Success') { return $reply.RoundtripTime }
        return -1
    } catch { return -2 }
}

function Start-LinkWatch($Link, [ipaddress]$Headset, $Directory, $HighMs, $Seconds) {
    if ($Headset) { Assert-LanPeer $Headset $Link }
    $null = [IO.Directory]::CreateDirectory($Directory)
    $path = Join-Path $Directory ("watch-{0:yyyyMMdd-HHmmss-fff}.csv" -f [datetime]::Now)
    $gateway = $Link.Gateway
    "Watching gateway $gateway and headset $(if ($Headset) { $Headset } else { '(omitted)' }). Ctrl+C stops."
    "Writing $path"
    $writer = [IO.StreamWriter]::new([IO.File]::Open($path,'CreateNew','Write','Read'))
    $g = [Net.NetworkInformation.Ping]::new()
    $h = [Net.NetworkInformation.Ping]::new()
    try {
        $writer.AutoFlush = $true
        $writer.WriteLine('Time,Gateway,GatewayMs,Headset,HeadsetMs,HighMs')
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $due = 0L
        while (!$Seconds -or $clock.Elapsed.TotalSeconds -lt $Seconds) {
            $time = [datetimeoffset]::Now.ToString('o')
            $gt = Start-Probe $g $gateway
            if ($Headset) { $ht = Start-Probe $h $Headset }
            $gm = Receive-Probe $gt
            $hm = if ($Headset) { Receive-Probe $ht }
            $writer.WriteLine("$time,$gateway,$gm,$Headset,$hm,$HighMs")
            if ($gm -lt 0 -or $gm -ge $HighMs -or ($Headset -and ($hm -lt 0 -or $hm -ge $HighMs))) {
                "$time  $(Format-Probe gateway $gm)  $(Format-Probe headset $hm)"
            }
            $due += 1000
            $delay = $due - $clock.ElapsedMilliseconds
            if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
            else { $due = $clock.ElapsedMilliseconds }
        }
    } finally {
        $writer.Dispose()
        $g.Dispose()
        $h.Dispose()
    }
}

function Format-Probe($Name,$Value) {
    if ($null -eq $Value) { return "$Name unmeasured" }
    if ($Value -eq -2) { return "$Name probe error" }
    if ($Value -eq -1) { return "$Name failed" }
    "$Name $Value ms"
}

function Get-ZeroIntervals($Result) {
    $start = [datetimeoffset]::FromUnixTimeSeconds($Result.start.timestamp.timesecs)
    foreach ($interval in $Result.intervals) {
        $sum = $interval.sum
        if (!$sum.omitted -and $sum.seconds -ge 0.9 -and $null -ne $sum.bytes -and $sum.bytes -eq 0) {
            $start.AddSeconds($sum.start)
        }
    }
}

function Start-LinkLoad($Link, [ipaddress]$Target, $Directory, $Minutes) {
    $exe = Get-Command iperf3.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$exe) { throw 'Optional load requires an existing iperf3.exe on PATH.' }
    if (!$Target) { throw 'Specify -Target with the IPv4 address of your LAN iperf3 server.' }
    Assert-LanPeer $Target $Link
    $null = [IO.Directory]::CreateDirectory($Directory)
    $file = Join-Path $Directory ("load-{0:yyyyMMdd-HHmmss-fff}.csv" -f [datetime]::Now)
    "Running iperf3 for $Minutes minute(s). This consumes LAN bandwidth."
    $json = & $exe.Source -c $Target.ToString() -t ($Minutes * 60) -i 1 -J
    if ($LASTEXITCODE) { throw 'iperf3 failed. No intervals saved.' }
    $result = ($json -join ' ') | ConvertFrom-Json
    if ($result.error -or !$result.intervals) { throw 'No usable intervals returned by iperf3.' }
    $zeros = @(Get-ZeroIntervals $result)
    $rows = @('Time') + @($zeros | ForEach-Object { $_.ToString('o') })
    [IO.File]::WriteAllLines($file,[string[]]$rows)
    "$($zeros.Count) zero-throughput intervals saved to $file"
}

function Read-Measurements($Directory, [datetime]$From, [datetime]$To) {
    $samples = [Collections.Generic.List[object]]::new()
    $zeros = [Collections.Generic.List[datetime]]::new()
    $bad = $files = 0
    $style = [Globalization.DateTimeStyles]::None
    if ([IO.Directory]::Exists($Directory)) {
        foreach ($file in [IO.Directory]::EnumerateFiles($Directory,'*.csv')) {
            $name = [IO.Path]::GetFileName($file)
            if ($name -notmatch '^(watch|load)-') { continue }
            $load = $Matches[1] -eq 'load'
            $reader = $null
            try {
                $header = $true
                # Allow the monitor's active writer to keep its handle open on Windows.
                $reader = [IO.StreamReader]::new([IO.File]::Open($file,'Open','Read','ReadWrite'))
                while ($null -ne ($line = $reader.ReadLine())) {
                    if ($header) {
                        $header = $false
                        $expected = if ($load) { 'Time' } else { 'Time,Gateway,GatewayMs,Headset,HeadsetMs,HighMs' }
                        if ($line -ne $expected) { $bad++; break }
                        $files++
                        continue
                    }
                    # Fixed schema, written with numeric values and literal IPv4 addresses only.
                    $cols = $line.Split(',')
                    $stamp = [datetimeoffset]::MinValue
                    if (![datetimeoffset]::TryParseExact($cols[0],'o',[cultureinfo]::InvariantCulture,$style,[ref]$stamp)) {
                        $bad++
                        continue
                    }
                    $t = $stamp.LocalDateTime
                    if ($t -lt $From -or $t -ge $To) { continue }
                    if ($load) { $zeros.Add($t); continue }
                    if ($cols.Count -ne 6 -or $cols[2] -notmatch '^(-[12]|\d{1,6})$' -or
                        $cols[4] -notmatch '^(-[12]|\d{1,6})?$' -or $cols[5] -notmatch '^[1-9]\d{0,5}$' -or
                        !$cols[1] -or ([bool]$cols[3] -ne [bool]$cols[4])) {
                        $bad++
                        continue
                    }
                    $samples.Add([pscustomobject]@{
                        Time=$t; G=[int]$cols[2]; H=if ($cols[4]) { [int]$cols[4] }; High=[int]$cols[5]
                        Pair="$($cols[1])/$($cols[3])"
                    })
                }
            } catch [IO.IOException], [UnauthorizedAccessException] { $bad++ }
            finally { if ($reader) { $reader.Dispose() } }
        }
    }
    [pscustomobject]@{Stress=@(Read-StressTimeline $Directory $From $To); Samples=@($samples | Sort-Object Time); Zeros=$zeros; Bad=$bad; Files=$files}
}
