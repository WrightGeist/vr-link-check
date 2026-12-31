# Receiver measurements are interval deltas. Keep only numbers, never browser text or SDP.
$LegacyStressColumns = 'Time,Kind,TargetMbps,Seconds,MediaBytes,FillBytes,Received,Lost,JitterUs,Frames,FrameGapMs,Audio,IntervalMsOrResult'
$StressColumns = "$LegacyStressColumns,ReceiverHidden,Bandwidth,Playback"
function ConvertTo-StressSample($Data) {
    $sample = [ordered]@{}
    foreach ($key in 'Ms','MediaBytes','FillBytes','Received','Lost','JitterUs','Frames','FrameGapMs','Audio') {
        $value = $Data.$key
        if ($value -isnot [long] -and $value -isnot [int]) { throw 'Invalid numeric sample.' }
        if ($value -lt 0 -or $value -gt 10000000000) { throw 'Sample outside range.' }
        $sample[$key] = $value
    }
    if ($sample.Ms -lt 1 -or $sample.Ms -gt 60000 -or $sample.Audio -gt 1) { throw 'Invalid measurement interval.' }
    $sample.ReceiverHidden = 0
    if ($Data.Contains('ReceiverHidden')) {
        $flag = $Data.ReceiverHidden
        if (($flag -isnot [int] -and $flag -isnot [long]) -or $flag -notin 0,1) { throw 'Invalid visibility flag.' }
        $sample.ReceiverHidden = $flag
    }
    [pscustomobject]$sample
}

function Get-StressResult($Samples, [int]$Target, [int]$Seconds, [bool]$Complete) {
    $ms = $media = $fill = $received = $lost = $frames = $audioGaps = $maxGap = 0L
    $hidden = $firstHidden = $withPlayback = $count = $visibleGap = $visibleSilence = 0
    $jitter = [Collections.Generic.List[long]]::new()
    foreach ($s in $Samples) {
        $count++
        if ($s.Frames -and $s.Audio) { $withPlayback++ }
        if ($s.ReceiverHidden) {
            if (!$hidden) { $firstHidden = $count }
            $hidden++
        }
        else {
            if ($s.FrameGapMs -ge 500) { $visibleGap++ }
            if (!$s.Audio) { $visibleSilence++ }
        }
        $ms += $s.Ms
        $media += $s.MediaBytes
        $fill += $s.FillBytes
        $received += $s.Received
        $lost += $s.Lost
        $frames += $s.Frames
        $jitter.Add($s.JitterUs)
        if (!$s.Audio) { $audioGaps++ }
        if ($s.FrameGapMs -gt $maxGap) { $maxGap = $s.FrameGapMs }
    }
    $jitter.Sort()
    $p95 = if ($jitter.Count) { $jitter[[math]::Ceiling(0.95 * $jitter.Count)-1] / 1000 }
    $loss = if ($received + $lost) { 100.0 * $lost / ($received + $lost) }
    $rate = if ($ms) { ($media + $fill) * 0.008 / $ms } else { 0 }
    # Interrupted runs and missing samples must never produce a passing grade.
    $Complete = $Complete -and $Samples.Count -eq $Seconds -and $ms -ge ($Seconds * 1000 - 100)
    $bandwidth = if (!$Complete) { 'INCOMPLETE' } elseif ($rate -lt 0.9 * $Target) { 'FAIL' } else { 'PASS' }
    $faults = @(
        if (!$hidden -and (!$received -or !$media -or !$frames)) { 'missing media or video frames' }
        if ($loss -gt 1) { 'media packet loss above 1%' }
        if ($p95 -gt 30) { 'p95 jitter above 30 ms' }
        if ($visibleGap) { 'video gap of at least 500 ms while visible' }
        if ($visibleSilence) { 'missing audio energy while visible' }
    )
    $playback = if (!$Complete) { 'INCOMPLETE' } elseif ($faults.Count) { 'FAIL' }
                elseif ($hidden) { 'INCONCLUSIVE' } else { 'PASS' }
    $issues = @(
        if (!$Complete) { 'incomplete measurements' }
        if ($bandwidth -eq 'FAIL') { 'bandwidth under 90% of target' }
        $faults
    )
    [pscustomobject]@{
        Bandwidth=$bandwidth
        Playback=$playback
        SampleCount=$count
        PlaybackSamples=$withPlayback
        FirstHiddenSample=$firstHidden
        HiddenIntervals=$hidden
        LostPackets=$lost
        Reasons=$issues
        Seconds=[math]::Round($ms/1000,2)
        Mbps=[math]::Round($rate,2)
        MediaMbps=if ($ms) { [math]::Round($media*0.008/$ms,2) } else { 0 }
        Loss=if ($null -ne $loss) { [math]::Round($loss,3) }
        JitterMs=if ($null -ne $p95) { [math]::Round($p95,2) }
        MaxGapMs=$maxGap
        AudioGaps=$audioGaps
        Frames=$frames
    }
}

function Get-PlaybackVisibility($Steps,[bool]$Preview) {
    $affected = @($Steps | Where-Object HiddenIntervals)
    if (!$affected.Count) { return }
    $total = ($Steps | Measure-Object SampleCount -Sum).Sum
    $hidden = ($affected | Measure-Object HiddenIntervals -Sum).Sum
    $both = ($Steps | Measure-Object PlaybackSamples -Sum).Sum
    $locations = foreach ($step in $affected) {
        if ($step.HiddenIntervals -eq 1) { "$($step.Target) Mbps, sample $($step.FirstHiddenSample)" }
        else { "$($step.Target) Mbps, $($step.HiddenIntervals) samples" }
    }
    $device = if ($Preview) { 'receiver' } else { 'headset' }
    $cause = if ($affected.LegacyVisibility -contains $true) {
        'This older recording reports a hidden page without exact timing. Samples with incoming media but no video frames are estimates.'
    } else { "The $device browser reported that the page was hidden or paused." }
    $coverage = if ($total -eq 1) { 'the only sample' } else { "$hidden of $total samples" }
    $evidence = if ($both -eq $total) {
        'The browser detected audio and video in every sample, but it cannot confirm continuous playback while hidden.'
    } else { "The browser detected both audio and video in $both of $total samples." }
    if (!($Steps | Where-Object { $_.LostPackets -or $null -eq $_.Loss })) {
        $evidence += ' No media packet loss was recorded.'
    }
    $retry = if ($Preview) { 'To verify playback, repeat PC preview with the sender and receiver visible in separate windows.' }
        elseif ($affected.Count -eq 1) { "To verify playback at $($affected[0].Target) Mbps, run a fixed speed test. Wear the headset and keep the test page in front." }
        else { 'To verify playback, repeat the test while wearing the headset. Keep the test page in front until it finishes.' }
    [pscustomobject]@{
        Explanation="$cause Playback could not be verified for $coverage ($($locations -join ' / '))."
        Evidence=$evidence
        Retry=$retry
    }
}

function Write-StressSample($Session,$Row) {
    $s = $Session
    if ($s.Samples.Count -ge $s.Seconds) { throw 'Too many samples' }
    # Wake notifications can arrive late. The receiver measures visibility with the media deltas.
    $s.Samples.Add($Row)
    $time = [datetimeoffset]::Now.ToString('o')
    $s.Log.WriteLine("$time,$($s.Kind),$($s.Target),$($s.StageSeconds),$($Row.MediaBytes),$($Row.FillBytes),$($Row.Received),$($Row.Lost),$($Row.JitterUs),$($Row.Frames),$($Row.FrameGapMs),$($Row.Audio),$($Row.Ms),$($Row.ReceiverHidden),,")
    if ($s.Samples.Count -lt $s.Seconds -and $s.Samples.Count % $s.StageSeconds -eq 0) {
        Complete-StressStage $s $true
        $s.Target = $s.Targets[$s.Stages.Count]
        $s.Credit = 0.0
    }
}

function Complete-StressStage($s,[bool]$Complete) {
    $start = $s.Stages.Count * $s.StageSeconds
    $rows = $s.Samples.GetRange($start, $s.Samples.Count - $start)
    $stage = Get-StressResult $rows $s.Target $s.StageSeconds $Complete
    $stage | Add-Member NoteProperty Target $s.Target
    $s.Stages += $stage
    if ($s.Log) {
        $time = [datetimeoffset]::Now.ToString('o')
        $marker = if ($stage.Bandwidth -eq 'INCOMPLETE') { 'INCOMPLETE' } else { 'COMPLETE' }
        $s.Log.WriteLine("$time,$($s.Kind),$($s.Target),$($s.StageSeconds),,,,,,,,,$marker,,$($stage.Bandwidth),$($stage.Playback)")
    }
}

function Get-StressInterruption($s,[string]$Cause='Receiver measurements stopped.') {
    if ($s.ReceiverWake -in 'hidden','frozen') {
        if ($s.Preview) { return "Receiver page was $($s.ReceiverWake). Check for browser suspension." }
        return "Receiver page was $($s.ReceiverWake). Possible headset sleep or browser suspension."
    }
    if ($s.SenderWake -in 'hidden','frozen') { return "PC sender page was $($s.SenderWake). Browser suspension is possible." }
    if ($s.Preview) { return "$Cause Check the preview windows for browser suspension or playback errors." }
    if ($s.Pings.Count -ge 3) {
        $recent = $s.Pings.GetRange($s.Pings.Count-3,3)
        if ($recent.Gateway -contains -1) { return "$Cause Recent gateway timeout. Check the PC-to-router path." }
        if ($recent.Headset -contains -1) { return "$Cause Recent headset timeout. Sleep or link loss is possible." }
        if ($recent.Gateway -notcontains -2 -and $recent.Headset -notcontains -2) {
            return "$Cause Both devices answered recent pings. Browser suspension or a stream issue is possible."
        }
    }
    "$Cause Insufficient evidence to distinguish sleep from link loss."
}

function Close-StressRun($Session,[bool]$Complete,[string]$Reason='') {
    $s = $Session
    if ($s.Result) { return }
    Complete-StressStage $s $Complete
    if ($VrLauncher -and $Reason) { $VrLauncher.Note=$Reason }
    $meanTarget = ($s.Targets | Measure-Object -Average).Average
    $result = Get-StressResult $s.Samples $meanTarget $s.Seconds $Complete
    # Roll up each grade separately, retaining the per-step evidence.
    foreach ($field in 'Bandwidth','Playback') {
        $grades = $s.Stages.$field
        $result.$field = if ($result.$field -eq 'INCOMPLETE' -or $grades -contains 'INCOMPLETE') { 'INCOMPLETE' }
            elseif ($grades -contains 'FAIL') { 'FAIL' }
            elseif ($grades -contains 'INCONCLUSIVE') { 'INCONCLUSIVE' }
            else { 'PASS' }
    }
    $result.Reasons = @(
        if ($Reason) { $Reason }
        foreach ($stage in $s.Stages) {
            if ($stage.Reasons.Count) { "$($stage.Target) Mbps | $($stage.Reasons -join ', ')" }
        }
        if ($result.HiddenIntervals) {
            $visibility = Get-PlaybackVisibility $s.Stages ($s.Kind -eq 'Preview')
            $visibility.Explanation
            $visibility.Evidence
            if ($result.Playback -eq 'INCONCLUSIVE') { $visibility.Retry }
        }
    )
    $result | Add-Member NoteProperty Stages $s.Stages
    $s.Result = $result
    $s.Finished = $s.Clock.ElapsedMilliseconds
    if ($s.Fill) { $s.Fill.Dispose(); $s.Fill = $null }
    if ($s.Log) { $s.Log.Dispose(); $s.Log = $null }
}

# Older exports recorded visibility only in their companion report. Never infer sleep from lost frames alone.
function Test-LegacyReceiverHidden($Path) {
    $name = [IO.Path]::GetFileName($Path)
    if ($name -notmatch '^stress-([0-9-]+)\.csv$') { return $false }
    $report = Join-Path ([IO.Path]::GetDirectoryName($Path)) "report-$($Matches[1]).html"
    if (![IO.File]::Exists($report) -or ([IO.FileInfo]$report).Length -gt 65536) { return $false }
    [IO.File]::ReadAllText($report).Contains('Receiver page was hidden or frozen during the session.')
}

function Read-StressTimeline($Directory,[datetime]$From,[datetime]$To,[string]$StageFile) {
    if (![IO.Directory]::Exists($Directory)) { return }
    $files = if ($StageFile) { $StageFile } else { [IO.Directory]::EnumerateFiles($Directory,'stress-*.csv') }
    foreach ($path in $files) {
        $reader=$null
        try {
            $header = $true
            $rows = [Collections.Generic.List[object]]::new()
            $finished = $false
            $last = $null
            $reader=[IO.StreamReader]::new([IO.File]::Open($path,'Open','Read','ReadWrite'))
            while ($null -ne ($line=$reader.ReadLine())) {
                if ($header) {
                    $legacy = $line -eq $LegacyStressColumns
                    if (!$legacy -and $line -ne $StressColumns) { throw 'Unknown stress format.' }
                    $legacyHidden = $legacy -and (Test-LegacyReceiverHidden $path)
                    $header = $false
                    continue
                }
                $c = $line.Split(',')
                if (($legacy -and $c.Count -ne 13) -or (!$legacy -and $c.Count -ne 16) -or $c[1] -cnotin 'LAN','Preview' -or $c[2] -notmatch '^\d{1,3}$' -or
                    $c[3] -notmatch '^\d{1,5}$') { throw 'Invalid stress record.' }
                $last = [datetimeoffset]::ParseExact($c[0],'o',[cultureinfo]::InvariantCulture).LocalDateTime
                if ($last -ge $To) { break }
                $label = "$($c[1]) stress $($c[2]) Mbps"
                if ($c[12] -cin 'PASS','FAIL','COMPLETE','INCOMPLETE') {
                    $finished = $true
                    if ($last -ge $From) {
                        $r = Get-StressResult $rows ([int]$c[2]) ([int]$c[3]) ($c[12] -ne 'INCOMPLETE')
                        if ($StageFile) {
                            $r | Add-Member NoteProperty Target ([int]$c[2])
                            $r | Add-Member NoteProperty Kind $c[1]
                            $r | Add-Member NoteProperty LegacyVisibility $legacyHidden
                            $rows.Clear()
                            $r
                            continue
                        }
                        $loss = if ($null -eq $r.Loss) { 'n/a' } else { "$($r.Loss)%" }
                        $jitter = if ($null -eq $r.JitterMs) { 'n/a' } else { "$($r.JitterMs) ms" }
                        $detail = if ($r.HiddenIntervals) { "playback unverified in $($r.HiddenIntervals) of $($r.SampleCount) samples" }
                                  else { "max video gap $($r.MaxGapMs) ms | audio gaps $($r.AudioGaps)" }
                        @{Time=$last; Text="$label | bandwidth $($r.Bandwidth) | playback $($r.Playback) | $($r.Seconds) s | received $($r.Mbps) Mbps, media $($r.MediaMbps) Mbps | loss $loss | jitter p95 $jitter | $detail"}
                    }
                    $rows.Clear()
                    continue
                }
                $finished = $false
                $row = ConvertTo-StressSample @{
                    Ms=[long]$c[12];MediaBytes=[long]$c[4];FillBytes=[long]$c[5];Received=[long]$c[6]
                    Lost=[long]$c[7];JitterUs=[long]$c[8];Frames=[long]$c[9];FrameGapMs=[long]$c[10];Audio=[long]$c[11]
                }
                if (!$legacy) {
                    if ($c[13] -cnotmatch '^[01]$') { throw 'Invalid visibility flag.' }
                    $row.ReceiverHidden = [int]$c[13]
                } elseif ($legacyHidden -and !$row.Frames -and $row.MediaBytes) {
                    $row.ReceiverHidden = 1
                }
                $rows.Add($row)
                if (!$StageFile -and $last -ge $From -and ($row.Lost -or $row.JitterUs -gt 30000 -or (!$row.ReceiverHidden -and ($row.FrameGapMs -ge 500 -or !$row.Audio)))) {
                    @{Time=$last; Text="$label | lost $($row.Lost) packets, jitter $($row.JitterUs/1000) ms, video gap $($row.FrameGapMs) ms, audio active $($row.Audio)"}
                }
            }
            if (!$finished -and $last -and $last -ge $From -and $last -lt $To) {
                if ($StageFile) {
                    # A live or interrupted recording can end before its final grade row.
                    $r = Get-StressResult $rows ([int]$c[2]) ([int]$c[3]) $false
                    $r | Add-Member NoteProperty Target ([int]$c[2])
                    $r | Add-Member NoteProperty Kind $c[1]
                    $r | Add-Member NoteProperty LegacyVisibility $legacyHidden
                    $r
                } else {
                    @{Time=$last; Text="$label | INCOMPLETE or in progress"}
                }
            }
        } catch {
            if ($StageFile) { throw 'Could not read the saved test.' }
            @{Time=$From;Text='Warning | unreadable or malformed stress file'}
        } finally { if ($reader) { $reader.Dispose() }
        }
    }
}
