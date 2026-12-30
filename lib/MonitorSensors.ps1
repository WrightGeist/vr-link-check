# Keep the driver sampler alive for the run. No subprocess launches in the one-second loop.
function Start-MonitorSensors {
    $s=@{Cpu=@(); Process=$null}
    try {
        for ($i=0; $i -lt [Environment]::ProcessorCount; $i++) {
            $counter=[Diagnostics.PerformanceCounter]::new('Processor','% Processor Time',"$i")
            $s.Cpu += $counter
            $null=$counter.NextValue()
        }
    } catch {
        foreach ($counter in $s.Cpu) { $counter.Dispose() }
        $s.Cpu=@()
    }
    $exe=Join-Path ([Environment]::SystemDirectory) 'nvidia-smi.exe'
    if (Test-Path -LiteralPath $exe) {
        try {
            $info=[Diagnostics.ProcessStartInfo]::new($exe,'-i 0 --query-gpu=utilization.gpu,utilization.encoder,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits -l 1')
            $info.UseShellExecute=$false
            $info.CreateNoWindow=$true
            $info.RedirectStandardOutput=$true
            $s.Process=[Diagnostics.Process]::Start($info)
            $s.Pending=$s.Process.StandardOutput.ReadLineAsync()
        } catch { Write-Verbose 'GPU readings unavailable.' }
    }
    $s
}

function Stop-MonitorSensors($s) {
    if (!$s) { return }
    foreach ($counter in $s.Cpu) { $counter.Dispose() }
    if ($s.Process) {
        try { if (!$s.Process.HasExited) { $s.Process.Kill(); $null=$s.Process.WaitForExit(1500) } }
        finally { $s.Process.Dispose() }
    }
}

function Read-MonitorSensors($s,$row) {
    try {
        $row.cpu=@(foreach ($counter in $s.Cpu) {
            $percent=$counter.NextValue()
            [int][math]::Clamp([double]$percent,0.0,100.0)
        })
    } catch { $row.cpu=@() }
    try {
        while ($s.Pending -and $s.Pending.IsCompleted) {
            $line=$s.Pending.GetAwaiter().GetResult()
            if ($null -eq $line) { $s.Pending=$null; break }
            $s.Pending=$s.Process.StandardOutput.ReadLineAsync()
            $fields=$line.Split(',')
            if ($fields.Length -ne 5) { continue }
            $values=@{}
            $keys='gpu','encoder','temp','used','total'
            for ($i=0;$i -lt 5;$i++) {
                $v=$fields[$i].Trim()
                if ($v -match '^\d+(\.\d+)?$') { $values[$keys[$i]]=[double]$v }
            }
            $s.Gpu=$values
            $s.GpuAt=$row.t
        }
        if ($s.Gpu -and $row.t-$s.GpuAt -lt 2500) {
            foreach ($k in $s.Gpu.Keys) { $row[$k]=$s.Gpu[$k] }
        }
    } catch { $s.Pending=$null }
}

function Read-MonitorNetwork($s,$nic,$row,$now) {
    try {
        $stats=$nic.GetIPStatistics()
        $delta=$now-$s.Tick
        if ($s.Stats -and $delta -gt 0) {
            $up=$stats.BytesSent-$s.Stats.BytesSent
            $down=$stats.BytesReceived-$s.Stats.BytesReceived
            if ($up -ge 0 -and $down -ge 0) {
                $row.tx=[math]::Round($up*.008/$delta,2)
                $row.rx=[math]::Round($down*.008/$delta,2)
            }
        }
        $s.Tick=$now
        $s.Stats=$stats
    } catch { $s.Stats=$null }
}
