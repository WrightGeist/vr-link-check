function Format-Stamp([datetime]$Time) { $Time.ToString('yyyy-MM-dd HH:mm:ss.fff',[cultureinfo]::InvariantCulture) }

function Get-Timeline($From,$To,$Stream,$History,$Measurements,$Dropouts) {
    foreach ($item in $Dropouts) {
        $detail = '{0} | {1:F3} s | {2} reset(s) | {3} | {4} watch row(s) | SteamVR +/-15 s = {5}' -f
            $item.Verdict,$item.Duration,$item.Resets,$item.Reason,$item.Samples,$item.Hints
        @{Time=$item.Time; Text=$detail}
    }
    foreach ($event in $History.Events) {
        if ($event.Time -lt $From -or $event.Time -ge $To) { continue }
        $label = switch ($event.Id) {
            10000 { 'NetworkProfile connected (10000)' }
            10001 { continue }
            12 { 'Kernel-General boot (12)' }
            13 { 'Kernel-General shutdown (13)' }
            109 { 'Kernel-Power shutdown (109)' }
        }
        if ($label) { @{Time=$event.Time;Text=$label} }
    }
    foreach ($drop in $History.Drops) {
        if ($drop.Time -ge $From -and $drop.Time -lt $To) {
            @{Time=$drop.Time;Text="NetworkProfile disconnected (10001) - $($drop.State)"}
        }
    }
    foreach ($t in $Stream.Inactive) { @{Time=$t;Text='Steam Link connection inactive'} }
    foreach ($t in $Stream.Starts) { @{Time=$t;Text='Steam Link UDP initialization'} }
    foreach ($event in $Measurements.Stress) { $event }
    foreach ($t in $Measurements.Zeros) { @{Time=$t;Text='iperf3 zero-throughput interval (~1 s)'} }
    foreach ($row in $Measurements.Samples) {
        if ($row.G -lt 0 -or $row.G -ge $row.High -or
            ($null -ne $row.H -and ($row.H -lt 0 -or $row.H -ge $row.High))) {
            @{Time=$row.Time;Text="$(Format-Probe gateway $row.G), $(Format-Probe headset $row.H)"}
        }
    }
}

function Format-Adapter($Adapter,$Share) {
    if (!$Adapter) { 'Default adapter unavailable or ambiguous.'; return }
    $date = $Adapter.DriverDate
    if (!$date) { $date = 'unknown' }
    if ($Share) {
        if ($date -notmatch '^[0-9/-]{8,10}$') { $date = 'withheld' }
        "Current adapter [masked] ($($Adapter.Type)), driver date $date"
    } else {
        "Current adapter $($Adapter.Name) / $($Adapter.Model), driver date $date, gateway $($Adapter.Gateway)"
    }
    if (!$Adapter.Settings.Count) { '  No power settings readable.' }
    foreach ($entry in $Adapter.Settings.GetEnumerator()) {
        if ($Share -and ($entry.Key -notmatch '^(Energy-Efficient Ethernet|Advanced EEE|Green Ethernet|Gigabit Lite|Power Saving Mode|EEE)$' -or
            $entry.Value -notmatch '^(Enabled|Disabled|On|Off|0|1)$')) { continue }
        "  $($entry.Key) = $($entry.Value)"
    }
}

function Format-LinkReport($From,$To,$Stream,$History,$Measurements,$Adapter,[switch]$Share) {
    $dropouts = @(Get-Dropouts $Stream $History $Measurements $Adapter)
    "vr-link-check | local time | $(Format-Stamp $From) to $(Format-Stamp $To) (exclusive)"
    if ($Share) { 'Shared copy. Addresses, device names, paths and free text withheld.' }
    'Verdicts are timestamp correlations, not proof of cause.'
    "SteamVR files read $($Stream.Files)/6, unreadable $($Stream.Errors). Watch rows $($Measurements.Samples.Count). Invalid data rows/files $($Measurements.Bad)."
    if ($Stream.First) { "Retained vrserver range $(Format-Stamp $Stream.First) to $(Format-Stamp $Stream.Last)" }
    if (!$Stream.First -or $Stream.Last -lt $From -or $Stream.First -ge $To) {
        'WARNING No vrserver coverage here. The reset count cannot establish whether streaming failed.'
    }
    if (!$History.NetworkSince -or $History.NetworkSince -gt $From) { 'WARNING NetworkProfile history missing or incomplete.' }
    if (!$History.SystemSince -or $History.SystemSince -gt $From) { 'WARNING System history missing or incomplete. Unchecked disconnects excluded.' }
    ''
    'Timeline | reset groups, Windows events, stress results, anomalous pings and zero throughput'
    $timeline = @(Get-Timeline $From $To $Stream $History $Measurements $dropouts | Sort-Object Time)
    if (!$timeline.Count) { '  No matching events.' }
    foreach ($row in $timeline) { "$(Format-Stamp $row.Time)  $($row.Text)" }
    ''
    "Summary | $($Stream.Resets.Count) observed resets in $($dropouts.Count) dropout(s)"
    foreach ($name in 'PC wired link dropped','Wi-Fi to the headset','Router stopped answering','Network looked fine','Not enough evidence') {
        '  {0,4}  {1}' -f @($dropouts | Where-Object Verdict -eq $name).Count,$name
    }
    $counted = @($History.Drops | Where-Object State -eq 'counted')
    $reboots = @($History.Drops | Where-Object State -eq 'near reboot')
    $other = $History.Drops.Count - $counted.Count - $reboots.Count
    if ($History.NetworkSince) {
        $inWindow = @($History.Drops | Where-Object { $_.Time -ge $From -and $_.Time -lt $To })
        $included = @($inWindow | Where-Object State -eq 'counted').Count
        "Window disconnects | $($inWindow.Count) recorded, $included counted, $($inWindow.Count - $included) excluded"
        "PC link drops per day | all retained profiles since $(Format-Stamp $History.NetworkSince)"
        "  $($counted.Count) counted, $($reboots.Count) near reboot excluded, $other unverified excluded. Only nonzero days shown."
        foreach ($day in $counted | Group-Object { $_.Time.ToString('yyyy-MM-dd') } | Sort-Object Name) {
            "  $($day.Name)  $($day.Count)"
        }
    } else { 'PC link history unavailable.' }
    Format-Adapter $Adapter $Share
    'Limits'
    '  NetworkProfile can include other adapters. A gateway timeout can also mean a wired fault or filtered ICMP.'
    '  Ping gaps, Wi-Fi interference, headset internals and frame timing cannot be resolved here.'
    '  Reset span measures first to last marker. SteamVR hints are periodic and can describe unrelated frames.'
    if (!$Measurements.Samples.Count) { '  No watch coverage. Only Windows disconnects can identify a link drop.' }
    ''
    "Unrecognized lines | $($Stream.Shapes.Count) shapes, $($Stream.Undated) undated lines across retained files"
    $n = 0
    foreach ($shape in $Stream.Shapes.GetEnumerator() | Sort-Object @{Expression='Value';Descending=$true},Key) {
        $n++
        $label = $shape.Key
        if ($Share) {
            # Never pass arbitrary text from a log to a shared report.
            $category = switch -Regex ($label) {
                'reset' { 'reset'; break }
                'time[ d-]*out' { 'timeout'; break }
                'packet[\s_-]*loss' { 'packet loss'; break }
                'disconnect' { 'disconnect'; break }
                default { 'Steam Link' }
            }
            $label = "$category shape $n"
        }
        '  {0,5}  {1}' -f $shape.Value,$label
    }
}
