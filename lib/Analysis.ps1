function Test-Reboot($Markers, [datetime]$Start, [datetime]$End) {
    foreach ($mark in $Markers) {
        if ($mark.Time -ge $Start.AddSeconds(-60) -and $mark.Time -le $End.AddSeconds(60)) {
            return $true
        }
    }
    return $false
}

function Get-LinkHistory($Windows) {
    $markers = @($Windows.Events | Where-Object Id -in 12,13,109)
    $pending = @{}
    $drops = foreach ($event in $Windows.Events) {
        $key = [string]$event.Profile
        if ($event.Id -eq 10000) {
            if ($pending.ContainsKey($key)) {
                $pending[$key].End = $event.Time
                $pending.Remove($key)
            }
        } elseif ($event.Id -eq 10001) {
            $state = if (!$Windows.SystemSince -or $event.Time -lt $Windows.SystemSince.AddSeconds(60)) {
                'system history unavailable'
            } elseif (Test-Reboot $markers $event.Time $event.Time) {
                'near reboot'
            } else { 'counted' }
            $drop = [pscustomobject]@{Time=$event.Time; End=$event.Time; State=$state}
            $pending[$key] = $drop
            $drop
        } else { $pending.Clear() }
    }
    [pscustomobject]@{
        Events=$Windows.Events; Markers=$markers; Drops=@($drops)
        NetworkSince=$Windows.NetworkSince; SystemSince=$Windows.SystemSince
    }
}

function Group-Resets($Stream) {
    $group = $null
    foreach ($time in $Stream.Resets) {
        if (!$group -or ($time - $group.End).TotalSeconds -gt 3 -or
            @($Stream.Starts | Where-Object { $_ -gt $group.End -and $_ -le $time }).Count) {
            if ($group) { $group }
            $group = [pscustomobject]@{Start=$time; End=$time; Count=1}
        } else {
            $group.End = $time
            $group.Count++
        }
    }
    if ($group) { $group }
}

function Get-Verdict($Group,$History,$Samples,$Adapter) {
    $start = $Group.Start
    $end = $Group.End
    $unknown = 'Not enough evidence'
    if (Test-Reboot $History.Markers $start $end) {
        return $unknown,'within 60 s of shutdown or boot'
    }
    $matched = @($History.Drops | Where-Object {
        $_.Time -le $end.AddSeconds(2) -and $_.End -ge $start.AddSeconds(-2)
    })
    if ($matched.Count) {
        $valid = @($matched | Where-Object State -eq 'counted')
        if (!$valid.Count) { return $unknown,'disconnect excluded by reboot check' }
        if ($Adapter -and $Adapter.Type -notmatch 'Ethernet') {
            return $unknown,'profile disconnected but current default adapter is not Ethernet'
        }
        return 'PC wired link dropped',("NetworkProfile 10001 at " + (($valid | ForEach-Object { $_.Time.ToString('HH:mm:ss') }) -join ', '))
    }
    if (!$Samples.Count) { return $unknown,'no watch samples here' }
    if (@($Samples.Pair | Sort-Object -Unique).Count -gt 1) { return $unknown,'different probe targets' }
    if ($Samples.G -contains -1) {
        if (!$History.NetworkSince -or $History.NetworkSince -gt $start.AddSeconds(-2)) {
            return $unknown,'gateway failed, disconnect history missing'
        }
        return 'Router stopped answering','gateway ping failed, no matching disconnect'
    }
    if ($Samples.G -contains -2) { return $unknown,'gateway probe error' }
    if (@($Samples | Where-Object { $_.G -ge $_.High }).Count) { return $unknown,'high gateway latency' }
    if ($Samples.H -contains -1) { return 'Wi-Fi to the headset','headset ping failed, gateway replied' }
    $previous = $start
    foreach ($row in $Samples) {
        if ($null -eq $row.H -or $row.H -eq -2) { return $unknown,'missing headset measurement' }
        if ($row.H -ge $row.High) { return $unknown,'high headset latency' }
        if (($row.Time - $previous).TotalSeconds -gt 1.5) { return $unknown,'gap in watch samples' }
        $previous = $row.Time
    }
    if (($end - $previous).TotalSeconds -gt 1.5) { return $unknown,'gap in watch samples' }
    return 'Network looked fine','both targets replied, check PC/app and SteamVR hints'
}

function Get-Dropouts($Stream,$History,$Measurements,$Adapter) {
    $all = $Measurements.Samples
    $index = 0
    foreach ($group in Group-Resets $Stream) {
        $from = $group.Start.AddSeconds(-1)
        $to = $group.End.AddSeconds(1)
        while ($index -lt $all.Count -and $all[$index].Time -lt $from) { $index++ }
        $rows = @(for ($j=$index; $j -lt $all.Count -and $all[$j].Time -le $to; $j++) { $all[$j] })
        $verdict,$reason = Get-Verdict $group $History $rows $Adapter
        # Attribution is periodic. Do not carry hints across a new session.
        $lower = $group.Start.AddSeconds(-15)
        $upper = $group.End.AddSeconds(15)
        foreach ($boundary in $Stream.Starts) {
            if ($boundary -gt $lower -and $boundary -le $group.Start) { $lower = $boundary }
            if ($boundary -gt $group.End -and $boundary -le $upper) { $upper = $boundary.AddTicks(-1) }
        }
        $names = @($Stream.Hints | Where-Object { $_.Time -ge $lower -and $_.Time -le $upper } |
            ForEach-Object Names | Sort-Object -Unique)
        [pscustomobject]@{
            Time=$group.Start; Duration=($group.End-$group.Start).TotalSeconds; Resets=$group.Count
            Hints=if ($names.Count) { $names -join ', ' } else { 'none nearby' }
            Verdict=$verdict; Reason=$reason; Samples=$rows.Count
        }
    }
}
