# Offline report. Only locally computed summaries and fixed status labels are included.
function Get-StressPingSummary($Pings,$Key) {
    $times = [Collections.Generic.List[int]]::new()
    $timeouts = $errors = 0
    foreach ($p in $Pings) {
        if ($p[$Key] -eq -1) { $timeouts++ }
        elseif ($p[$Key] -lt 0) { $errors++ }
        else { $times.Add($p[$Key]) }
    }
    $times.Sort()
    $latency = if ($times.Count) {
        $p95 = $times[[math]::Ceiling(.95 * $times.Count)-1]
        "$p95 ms p95 · $($times[-1]) ms peak"
    } else { 'No replies' }
    "$latency · $timeouts timeouts · $errors probe errors"
}

function Write-StressReport($s) {
    $r = $s.Result
    $best = $s.Stages | Where-Object Bandwidth -eq PASS | Select-Object -Last 1
    $summary = if ($s.Targets.Count -eq 1) { "$($s.Targets[0]) Mbps test" }
    elseif ($best) { "Highest passing bandwidth · $($best.Target) Mbps" } else { 'No passing bandwidth recorded' }
    $when = if ($s.StartedAt) { $s.StartedAt.ToString('yyyy-MM-dd HH:mm:ss') } else { 'Playback did not start' }
    $rows = for ($i=0; $i -lt $s.Targets.Count; $i++) {
        $rate = $s.Targets[$i]
        $step = $s.Stages[$i]
        if (!$step) { "<tr><th>$rate</th><td colspan='8'>Not run</td></tr>"; continue }
        $loss = if ($null -ne $step.Loss) { "$($step.Loss)%" } else { '—' }
        $jitter = if ($null -ne $step.JitterMs) { "$($step.JitterMs) ms" } else { '—' }
        $silence = if ($step.HiddenIntervals -or !$step.Seconds) { '—' } else { $step.AudioGaps }
        $gap = if ($step.Frames -and !$step.HiddenIntervals) { "$($step.MaxGapMs) ms" } else { '—' }
        "<tr><th>$rate</th><td class='$($step.Bandwidth)'>$($step.Bandwidth)</td><td class='$($step.Playback)'>$($step.Playback)</td><td>$($step.Mbps)</td><td>$($step.MediaMbps)</td><td>$loss</td><td>$jitter</td><td>$gap</td><td>$silence</td></tr>"
    }
    $notes = @(
        foreach ($reason in $r.Reasons) { [Net.WebUtility]::HtmlEncode($reason) }
        if ($s.SteamVR) { 'SteamVR was running when the test launched. Other traffic may affect these readings.' }
        if ($s.LegacyVisibility) { 'Regraded from the original CSV. The session report recorded a hidden or frozen receiver. Intervals with incoming media and no frames are treated as unverified.' }
        elseif ($s.ReceiverHidden) { 'Receiver page was hidden or frozen during the session. This may indicate sleep or a tab switch.' }
        if ($s.SenderHidden) { 'PC sender page was hidden or frozen during the session.' }
        if ($s.Preview) { 'PC preview only. This run did not measure headset Wi-Fi.' }
    )
    $network = if ($s.Pings.Count) {
        "<p>Gateway · $(Get-StressPingSummary $s.Pings 'Gateway')</p><p>Headset · $(Get-StressPingSummary $s.Pings 'Headset')</p>"
    } else { '<p>No LAN probes recorded.</p>' }
    $html = @"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>VR Link Check · $when</title>
<style>
body{font:16px/1.5 system-ui,sans-serif;background:#f4f7fa;color:#16263b;margin:5vw auto;padding:0 4vw;max-width:1100px}
header{border-top:5px solid #157865;padding-top:1em}small{font-weight:700;letter-spacing:.08em;text-transform:uppercase}
h1{letter-spacing:-.035em;line-height:1.25;margin:16px 0;font-size:clamp(20px,3vw,32px)}h1 span{white-space:nowrap}h2{font-size:19px;margin:26px 0 8px}
p{margin:6px 0}section{overflow:auto}table{font-variant-numeric:tabular-nums;background:white;width:100%;border-collapse:collapse;text-align:right}
td,th{padding:12px 8px;border-bottom:1px solid #dbe3ea;white-space:nowrap}thead{font-size:14px;background:#e4edf3}
.PASS{color:#096854}.INCONCLUSIVE{color:#8a5705}.FAIL,.INCOMPLETE{color:#ab3822}td:nth-child(2),td:nth-child(3){font-weight:700}
aside{color:#64411b;background:#fff2d7;padding:14px;margin:18px 0}aside:empty{display:none}
footer{border-top:1px solid #ccd5dd;margin-top:26px;padding:14px 0;font-size:14px;color:#475770}
</style>
<header><small>VR Link Check · $($s.Kind) · $when</small>
<h1><span>Bandwidth <b class="$($r.Bandwidth)">$($r.Bandwidth)</b></span> &nbsp; <span>Playback <b class="$($r.Playback)">$($r.Playback)</b></span></h1>
<p><strong>$summary</strong></p>
<p>$($r.Seconds) s measured of $($s.Seconds) s planned · $($s.StageSeconds) s per step · $($r.Frames) frames</p></header>
<aside>$($notes -join '<br>')</aside>
<h2>Throughput and playback</h2>
<section><table><thead><tr><th>Target Mbps</th><th>Bandwidth</th><th>Playback</th><th>Total Mbps</th><th>A/V Mbps</th><th>RTP loss</th><th>Jitter p95</th><th>Max gap</th><th>Silent intervals</th></tr></thead>
<tbody>$($rows -join '')</tbody></table></section>
<h2>Network probes</h2>$network
<h2>Last reported screen state</h2><p>PC · $($s.SenderWake) &nbsp; / &nbsp; Receiver · $($s.ReceiverWake)</p>
<footer>Total rate includes TCP fill traffic. Bandwidth passes at 90% of target. A/V is the measured media rate. When the receiver is hidden, frame gaps and audio gaps are unavailable for grading. The actual Steam Link limit may differ. A headset timeout alone cannot distinguish sleep from a dropped connection.</footer></html>
"@
    [IO.File]::WriteAllText($s.ReportPath,$html)
}
