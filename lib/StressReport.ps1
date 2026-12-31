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
        "<tr><th scope='row'>$rate</th><td data-label='Bandwidth' class='$($step.Bandwidth)'>$($step.Bandwidth)</td><td data-label='Playback' class='$($step.Playback)'>$($step.Playback)</td><td data-label='Total Mbps'>$($step.Mbps)</td><td data-label='A/V Mbps'>$($step.MediaMbps)</td><td data-label='RTP loss'>$loss</td><td data-label='Jitter p95'>$jitter</td><td data-label='Max gap'>$gap</td><td data-label='Silent intervals'>$silence</td></tr>"
    }
    $notes = @(
        foreach ($reason in $r.Reasons) { [Net.WebUtility]::HtmlEncode($reason) }
        if ($s.SteamVR) { 'SteamVR was running when the test launched. Other traffic may affect these readings.' }
        if ($s.LegacyVisibility) { 'Regraded from the original CSV. The session report recorded a hidden or frozen receiver. Intervals with incoming media and no frames are treated as unverified.' }
        if ($s.SenderHidden) { 'PC sender page was hidden or frozen during the session.' }
        if ($s.Preview) { 'PC preview only. This run did not measure headset Wi-Fi.' }
    )
    $network = if ($s.Pings.Count) {
        "<p>Gateway · $(Get-StressPingSummary $s.Pings 'Gateway')</p><p>Headset · $(Get-StressPingSummary $s.Pings 'Headset')</p>"
    } else { '<p>No LAN probes recorded.</p>' }
    $theme=Get-LinkTheme
    $html = @"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>VR Link Check · $when</title>
<style>
$($theme.Css)
.heading{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px}
body{font:15px/1.5 'Cascadia Mono',Consolas,'Liberation Mono',monospace;background:var(--page);color:var(--ink);margin:32px auto;padding:0 3vw;max-width:1120px}
header{border-top:3px solid var(--accent);padding-top:1em}small{font-weight:700;letter-spacing:.08em;text-transform:uppercase}
h1{letter-spacing:-.035em;line-height:1.25;margin:16px 0;font-size:clamp(19px,2.4vw,28px)}h1 span{display:inline-block}h2{font-size:19px;margin:26px 0 8px}
p{margin:6px 0}section{overflow:auto;border:1px solid var(--line);border-radius:4px}table{font-variant-numeric:tabular-nums;background:var(--base);width:100%;border-collapse:collapse;text-align:right}
td,th{padding:10px 9px;border-bottom:1px solid var(--rule);white-space:nowrap}thead{font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:var(--muted);background:var(--soft)}
tr:last-child td{border-bottom:none}tbody tr:hover{background:var(--soft)}tr>:nth-child(2),tr>:nth-child(3){text-align:left}
.PASS{color:var(--accent)}.INCONCLUSIVE{color:var(--warning)}.FAIL{color:var(--error)}.INCOMPLETE{color:var(--warning)}td:nth-child(2),td:nth-child(3){font-weight:700}
aside{color:var(--warning);background:var(--warning-bg);padding:14px;margin:18px 0}aside:empty{display:none}
footer{border-top:1px solid var(--line);margin-top:26px;padding:14px 0;font-size:14px;color:var(--muted)}
@media(max-width:960px){
  table,tbody{display:block}
  thead{position:absolute;clip-path:inset(50%);width:1px;height:1px;overflow:hidden}
  tbody tr{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));text-align:left}
  tbody th{grid-column:1/-1;background:var(--soft)}
  tbody th::before{content:'Target '}
  tbody th::after{content:' Mbps'}
  td{border:0;padding:6px 10px;white-space:normal;overflow-wrap:anywhere}
  td[data-label]::before{content:attr(data-label);display:block;font-size:13px;color:var(--muted);font-weight:400}
}
</style>
<header><div class="heading"><small>VR Link Check · $($s.Kind) · $when</small>$($theme.Switch)</div>
<h1><span>Bandwidth <b class="$($r.Bandwidth)">$($r.Bandwidth)</b></span> <span>Playback <b class="$($r.Playback)">$($r.Playback)</b></span></h1>
<p><strong>$summary</strong></p>
<p>$($r.Seconds) s measured of $($s.Seconds) s planned · $($s.StageSeconds) s per step · $($r.Frames) frames</p></header>
<aside>$($notes -join '<br>')</aside>
<h2>Throughput and playback</h2>
<section><table><thead><tr><th>Target Mbps</th><th>Bandwidth</th><th>Playback</th><th>Total Mbps</th><th>A/V Mbps</th><th>RTP loss</th><th>Jitter p95</th><th>Max gap</th><th>Silent intervals</th></tr></thead>
<tbody>$($rows -join '')</tbody></table></section>
<h2>Network probes</h2>$network
<h2>Last reported screen state</h2><p>PC · $($s.SenderWake) &nbsp; / &nbsp; Receiver · $($s.ReceiverWake)</p>
<footer>Total rate includes TCP fill traffic. Bandwidth passes at 90% of target. A/V is the measured media rate. When the receiver is hidden, frame gaps and audio gaps are unavailable for grading. The actual Steam Link limit may differ. A headset timeout alone cannot distinguish sleep from a dropped connection.</footer><script>$($theme.Js)</script></html>
"@
    [IO.File]::WriteAllText($s.ReportPath,$html)
}
