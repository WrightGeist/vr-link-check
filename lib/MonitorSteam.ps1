# Read only complete new lines. The writer may rotate or still be appending to the file.
function Read-MonitorTail($source,$file) {
    $stream=$null
    try {
        $stream=[IO.File]::Open($file.FullName,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $n=$stream.Length
        # A log can be rewritten in place between samples, even at the same length.
        $changed=$n -lt $source.offset -or $source.created -ne $file.CreationTimeUtc.Ticks
        if (!$changed -and $source.tail) {
            $check=[byte[]]::new($source.tail.Length)
            $stream.Position=$source.offset-$check.Length
            $changed=$stream.Read($check,0,$check.Length) -ne $check.Length -or
                ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($source.tail,$check)
        }
        if ($changed) {
            $source.Clear()
            $source.created=$file.CreationTimeUtc.Ticks
            $source.offset=0L
        }
        if ($n -eq $source.offset) { return }
        if ($file.Extension -eq '.csv' -and !$source.columns) {
            $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true,1024,$true)
            try { $header=$reader.ReadLine() } finally { $reader.Dispose() }
            if (!$header) { return }
            $cols=$header.Split(',')
            $indexes=@{}
            foreach ($key in 'WGP Release (realtime)','Encode Start','Encode End','Decode Start','Decode End') {
                $index=[array]::IndexOf($cols,$key)
                if ($index -lt 0) { return }
                $indexes[$key]=$index
            }
            $source.columns=$indexes
        }
        $start=[math]::Max([long]$source.offset, [long]($n-1048576))
        $stream.Position=$start
        $bytes=[byte[]]::new($n-$start)
        $count=$stream.Read($bytes,0,$bytes.Length)
        if (!$count) { return }
        $end=[array]::LastIndexOf($bytes,[byte]10,$count-1)
        if ($end -lt 0) { return }
        $skip=$start -gt $source.offset
        $source.offset=$start+$end+1
        $source.tail=[byte[]]::new([math]::Min(256,$end+1))
        [array]::Copy($bytes,$end+1-$source.tail.Length,$source.tail,0,$source.tail.Length)
        $lines=[Text.Encoding]::UTF8.GetString($bytes,0,$end).Split([char]10)
        if ($skip) { $lines[0]='' }
        $lines
    } finally { if ($stream) { $stream.Dispose() } }
}

function Read-MonitorServerLine($state,$line,$events) {
    if ($line.Length -lt 30 -or $line -notmatch 'vrlink:\s*(.*)$') { return }
    $body=$Matches[1]
    $time=[datetime]::MinValue
    if (![datetime]::TryParseExact($line.Substring(0,28),'ddd MMM d yyyy HH:mm:ss.fff',
        [cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::AllowWhiteSpaces,[ref]$time)) { return }
    $at=([datetimeoffset]$time).ToUnixTimeMilliseconds()
    if ($at -lt $state.from) { return }
    $state.seen=$true
    if ($body -match 'Timed out waiting for another accepted video packet|HandleUnrecoverableError') {
        $marker=$Matches[0]
        if ($state.previous -and $marker -ne $state.previous -and [math]::Abs($at-$state.resetAt) -le 100) {
            $state.previous=$null
            return
        }
        $state.previous=$marker
        $state.resetAt=$at
        $events.Add(@{t=$at;kind='Reset';text='Steam Link stream reset'})
    } elseif ($body -match 'Connection inactive') {
        $events.Add(@{t=$at;kind='Link';text='Steam Link inactive'})
    } elseif ($body -match '^SVLDataLinkTransferUDP::Init\b') {
        $events.Add(@{t=$at;kind='Link';text='Steam Link initialization'})
    } elseif ($body -match '^\[ProblemAttribution\]\s+(\d+) frames, (outcomes:|no problems)') {
        $count=[int]$Matches[1]
        $missed=if ($body -match '\bNotDisplayed\s+(\d+)') { [int]$Matches[1] } else { 0 }
        if ($count) {
            $events.Add(@{t=$at;kind='Frames';frames=$count;missed=$missed;text="$missed not displayed / $count frames"})
        }
    } elseif ($body -match '^\[ProblemAttribution\]\s+causes:') {
        $flags=[regex]::Matches($body,'\b(AppSlow|NetworkSlow|PingSpike|HostRxLoss|ClientRxLoss|PreEncodeSlow|EncodeSlow|PreDecodeSlow|DecodeSlow|RetransmitRequested|AudioClientDrop|Holdoff)\s+[1-9]\d*\b')
        if ($flags.Count) { $events.Add(@{t=$at;kind='Hints';text=$flags.Value -join ' · '}) }
    }
}

function Read-MonitorFrames($state,$source,$lines,$groups) {
    $map=$source.columns
    foreach ($line in $lines) {
        if (!$line -or $line[0] -notmatch '[0-9]') { continue }
        $f=$line.Split(',')
        $stamp=0L
        if (![long]::TryParse($f[$map['WGP Release (realtime)']],[ref]$stamp)) { continue }
        if ($stamp -lt $state.from*1000 -or $stamp -gt $state.until*1000) { continue }
        $key=[long][math]::Floor($stamp/1000000.0)*1000
        if (!$groups.ContainsKey($key)) {
            $groups[$key]=@{t=$key;count=0;spacing=0;intervals=0;encode=0;encoded=0;decode=0;decoded=0}
        }
        $g=$groups[$key]
        $g.count++
        $gap=$stamp-$source.prev
        if ($source.prev -and $gap -gt 0 -and $gap -lt 1000000) {
            $g.spacing+=$gap
            $g.intervals++
        }
        $source.prev=$stamp
        foreach ($stage in 'Encode','Decode') {
            $a=$b=0L
            if ([long]::TryParse($f[$map["$stage Start"]],[ref]$a) -and
                [long]::TryParse($f[$map["$stage End"]],[ref]$b) -and $a -gt 0 -and $b -gt $a -and $b-$a -lt 1000000) {
                $g[$stage]+=$b-$a
                $g["$($stage)d"]++
            }
        }
    }
}

function Read-MonitorSteam($state,$row,$events) {
    if (!$state.dir -or ![IO.Directory]::Exists($state.dir)) { $row.logs='Unavailable'; return }
    $state.until=[datetimeoffset]::Now.ToUnixTimeMilliseconds()+1000
    $groups=@{}
    $row.logs='Waiting'
    try {
        $server=[IO.FileInfo]::new((Join-Path $state.dir 'vrserver.txt'))
        if ($server.Exists) {
            foreach ($line in (Read-MonitorTail $state.server $server)) {
                Read-MonitorServerLine $state $line $events
            }
            $row.logs=if ($state.seen) { 'Linked' } else { 'Waiting' }
        }
        # Windows can defer LastWriteTime updates while SteamVR holds a file open.
        $files=@(([IO.DirectoryInfo]$state.dir).EnumerateFiles('vrlink_aftm_*.csv') | Sort-Object Name -Descending)
        foreach ($file in $files) {
            if ($file -ne $files[0] -and $file.LastWriteTimeUtc -lt $state.start -and !$state.files.ContainsKey($file.Name)) { continue }
            if (!$state.files.ContainsKey($file.Name)) { $state.files[$file.Name]=@{} }
            $source=$state.files[$file.Name]
            if ($source.offset -eq $file.Length -and $source.created -eq $file.CreationTimeUtc.Ticks -and
                $source.modified -eq $file.LastWriteTimeUtc.Ticks) { continue }
            $source.modified=$file.LastWriteTimeUtc.Ticks
            $lines=Read-MonitorTail $source $file
            if ($lines -and $source.columns) { Read-MonitorFrames $state $source $lines $groups }
        }
    } catch {
        $row.logs='Read error'
        Write-Verbose "Steam log reader line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)"
    }
    if ($groups.Count) { $row.timing=@($groups.Values) }
}
