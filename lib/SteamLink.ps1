function Find-SteamLogs {
    foreach ($key in @('HKCU:\Software\Valve\Steam','HKLM:\SOFTWARE\WOW6432Node\Valve\Steam','HKLM:\SOFTWARE\Valve\Steam')) {
        $field = if ($key.StartsWith('HKCU')) { 'SteamPath' } else { 'InstallPath' }
        $path = Get-ItemPropertyValue -LiteralPath $key -Name $field -ErrorAction SilentlyContinue
        if ($path -and $path -match '^[a-z]:[\\/]') {
            $dir = Join-Path $path logs
            if (Test-Path -LiteralPath $dir -PathType Container) { return $dir }
        }
    }
}

function Get-LineShape([string]$message) {
    $message = $message -replace '^\s*\[\w+\]\s*-\s*',''
    $message = $message -replace '\b[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\b','<guid>'
    $message = $message -replace '(?:[a-f0-9]{2}[:-]){5}[a-f0-9]{2}','<mac>'
    $message = $message -replace '\b(?:\d{1,3}\.){3}\d{1,3}\b','<ip>'
    $message = $message -replace '0x[\da-f]+|[-+]?\d+(?:\.\d+)?','#'
    return ($message -replace '[\s\p{C}]+',' ').Trim()
}

# Reader contract: local reset times, attribution hints (Time, Names),
# inactive and start times, server coverage, shape counts and diagnostics.
function Read-SteamLink([string]$Directory, [datetime]$From, [datetime]$To) {
    $resets = [Collections.Generic.List[datetime]]::new()
    $hints = [Collections.Generic.List[object]]::new()
    $inactive = [Collections.Generic.List[datetime]]::new()
    $starts = [Collections.Generic.List[datetime]]::new()
    $shapes = @{}
    $first = $last = $null
    $files = $badTime = $errorsRead = 0
    $keywords = [regex]::new('(?i)vrlink|reset|time[ d-]*out|packet[\s_-]*loss|disconnect|HandleUnrecoverableError|ProblemAttribution|Connection inactive','Compiled')
    $causes = [regex]'(?i)\b(AppSlow|NetworkSlow|PingSpike|HostRxLoss|ClientRxLoss|PreEncodeSlow|EncodeSlow|DecodeSlow|RetransmitRequested|WgpGap|WgpOutOfOrder|Holdoff)\b(?:[\s:=]+(\d+))?'
    $style = [Globalization.DateTimeStyles]::AllowWhiteSpaces
    $culture = [Globalization.CultureInfo]::InvariantCulture
    foreach ($base in 'vrserver','vrcompositor','vrmonitor') {
        $pending = $null
        foreach ($suffix in '.previous.txt','.txt') {
            if (!$Directory) { continue }
            $file = Join-Path $Directory ($base + $suffix)
            if (![IO.File]::Exists($file)) { continue }
            $reader = $null
            try {
                $stream = [IO.File]::Open($file,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
                $reader = [IO.StreamReader]::new($stream)
                $files++
                $tail = $null
                $seen = $false
                while ($null -ne ($line = $reader.ReadLine())) {
                    $interesting = $keywords.IsMatch($line)
                    if (!$interesting) {
                        if ($base -ne 'vrserver') { continue }
                        if ($seen) {
                            if ($line.Length -ge 28 -and $line[24] -eq '.') { $tail = $line }
                            continue
                        }
                    }
                    $time = [datetime]::MinValue
                    if ($line.Length -lt 28 -or ![datetime]::TryParseExact($line.Substring(0,28),
                            'ddd MMM d yyyy HH:mm:ss.fff',$culture,$style,[ref]$time)) {
                        if ($interesting) {
                            $badTime++
                            $shape = "[undated] " + (Get-LineShape $line)
                            $shapes[$shape]++
                        }
                        continue
                    }
                    if ($base -eq 'vrserver') {
                        $seen = $true
                        if (!$first -or $time -lt $first) { $first = $time }
                        if (!$last -or $time -gt $last) { $last = $time }
                    }
                    if (!$interesting -or $time -lt $From -or $time -ge $To) { continue }
                    $message = $line.Substring(28).Trim()
                    if ($message -match '\bvrlink:\s*(.*)$') {
                        $body = $Matches[1]
                        if ($body -match 'Timed out waiting for another accepted video packet|HandleUnrecoverableError') {
                            # Pair complementary markers once, even across a rollover.
                            $kind = $Matches[0]
                            if ($pending -and $pending.Kind -ne $kind -and
                                [math]::Abs(($time - $pending.Time).TotalMilliseconds) -le 100) {
                                $pending = $null
                            } else {
                                $resets.Add($time)
                                $pending = @{Kind=$kind;Time=$time}
                            }
                            continue
                        }
                        if ($body -match 'Connection inactive') { $inactive.Add($time); continue }
                        if ($body -match '^SVLDataLinkTransferUDP::Init\b') {
                            # Session boundary only. Never take a peer address from it.
                            $starts.Add($time)
                            continue
                        }
                        if ($body -match '\[ProblemAttribution\]') {
                            $names = foreach ($match in $causes.Matches($body)) {
                                if ($match.Groups[2].Value -ne '0') { $match.Groups[1].Value }
                            }
                            if ($names) {
                                $hints.Add([pscustomobject]@{Time=$time;Names=@($names)})
                                continue
                            }
                            if ($body -match '\d+ frames, (no problems|outcomes:)|\(\d+\) with:\s*$') { continue }
                        }
                    }
                    $shape = Get-LineShape $message
                    $shapes[$shape]++
                }
                # Files are chronological. Only parse the last ordinary timestamp for coverage.
                if ($tail -and [datetime]::TryParseExact($tail.Substring(0,28),
                    'ddd MMM d yyyy HH:mm:ss.fff',$culture,$style,[ref]$time) -and $time -gt $last) {
                    $last = $time
                }
            } catch [IO.IOException], [UnauthorizedAccessException] {
                $errorsRead++
            } finally {
                if ($reader) { $reader.Dispose() }
            }
        }
    }
    [pscustomobject]@{
        Resets=@($resets | Sort-Object); Hints=$hints; Inactive=$inactive; Starts=$starts
        First=$first; Last=$last; Files=$files; Errors=$errorsRead; Shapes=$shapes; Undated=$badTime
    }
}
