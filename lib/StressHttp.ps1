. "$PSScriptRoot/Theme.ps1"

# Single session. Fixed pages, no file mapping, CORS, external resources or arbitrary peers.
# Use TCP directly to avoid machine-wide HTTP.sys URL reservations.
function Get-StressAddress($Link,[ipaddress]$Destination) {
    $peer=$Destination.GetAddressBytes()
    foreach ($u in $Link.Nic.GetIPProperties().UnicastAddresses) {
        if ($u.Address.AddressFamily -ne 'InterNetwork') { continue }
        $own=$u.Address.GetAddressBytes()
        $mask=$u.IPv4Mask.GetAddressBytes()
        $same=$true
        for ($i=0; $i -lt 4; $i++) {
            if (($own[$i] -band $mask[$i]) -ne ($peer[$i] -band $mask[$i])) { $same=$false; break }
        }
        if ($same) { return $u.Address }
    }
}

function Resolve-StressRoute($Header,$Local,$Session) {
    if (!$Local -and $Session.Pair -and $Header -cmatch '^GET /([a-f0-9]{16})/? HTTP/1\.[01]\r?\n') {
        return @{Key=$Matches[1]; Route='Page'}
    }
    # Stable browser addresses. The page's <base> scopes scripts and requests to this run.
    if ($Header -cmatch '^GET / HTTP/1\.[01]\r?\n') {
        if (!$Local -and $Session.Pair) { return @{Route='JoinPage'} }
        $key = if ($Local) { $Session.SenderKey } else { $Session.ReceiverKey }
        return @{Key=$key; Route='Page'}
    }
    if (!$Local -and $Session.Pair) {
        if ($Header -cmatch '^GET /keypad HTTP/1\.[01]\r?\n') { return @{Route='Keypad'} }
        if ($Header -cmatch '^POST /join HTTP/1\.[01]\r?\n') { return @{Route='POST join'} }
    }
    if ($Local -and $Session.Preview -and $Header -cmatch '^GET /receive/? HTTP/1\.[01]\r?\n') {
        return @{Key=$Session.ReceiverKey; Route='Page'}
    }
    if ($Header -cnotmatch '^(GET|POST) /([a-f0-9]{10}(?:[a-f0-9]{6})?)/([a-z]+) HTTP/1\.[01]\r?\n') { throw 'Unknown path' }
    @{Key=$Matches[2]; Route="$($Matches[1]) $($Matches[3])"}
}

function Receive-StressRequest($Client,$Buffer,$Session) {
    $socket = $Client.Client
    # A readable socket can have new bytes or a closed peer. Check the peek
    # itself so a sample arriving between Available and Poll is never discarded.
    if (!$socket.Poll(0,[Net.Sockets.SelectMode]::SelectRead)) { return }
    $n = $socket.Receive($Buffer, [Net.Sockets.SocketFlags]::Peek)
    if (!$n) { throw 'Closed' }
    $text = [Text.Encoding]::ASCII.GetString($Buffer,0,$n)
    $end = $text.IndexOf("`r`n`r`n",[StringComparison]::Ordinal)
    if ($end -gt 8192 -or ($end -lt 0 -and $n -gt 8192)) { throw 'Large header' }
    if ($end -lt 0) { return }
    $header = $text.Substring(0,$end)
    $local = $socket.LocalEndPoint.Address.Equals([ipaddress]::Loopback)
    $request = Resolve-StressRoute $header $local $Session
    $hostPort = $socket.LocalEndPoint.ToString()
    $hostPattern = [regex]::Escape($hostPort)
    if ($header -notmatch "(?im)^Host: $hostPattern\r?$" -or $header -match '(?im)^Transfer-Encoding:') { throw 'Invalid host' }
    $size = 0
    if ($request.Route.StartsWith('POST ')) {
        if ($header -notmatch "(?im)^Origin: http://$hostPattern\r?$" -or
            $header -notmatch '(?im)^Content-Length: (\d{1,5})\r?$') { throw 'Invalid POST' }
        $size = [int]$Matches[1]
        if ($size -gt 32768) { throw 'Large body' }
    }
    if ($n -lt $end+4+$size) { return }
    $length = $end+4+$size
    $read = 0
    while ($read -lt $length) {
        $part = $socket.Receive($Buffer,$read,($length-$read),[Net.Sockets.SocketFlags]::None)
        if (!$part) { throw 'Closed' }
        $read += $part
    }
    $request.Body = $text.Substring($end+4,$size)
    $request
}

function Send-StressReply($Client,[string]$Body,[string]$Type='text/plain',$Streaming=$false,[int]$FramePort=0) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
    # Only a launcher-owned PC page may be embedded in its loopback parent.
    $ancestors = if ($VrLauncher -and $Client.Client.LocalEndPoint.Address.Equals([ipaddress]::Loopback)) {
        "http://127.0.0.1:$($VrLauncher.Port)"
    } else { "'none'" }
    $children = if ($FramePort) { "http://127.0.0.1:$FramePort" } else { "'none'" }
    $lines = @(
        'HTTP/1.1 200 OK'
        "Content-Type: $Type"
        'Cache-Control: no-store'
        'Connection: close'
        'Referrer-Policy: no-referrer'
        'X-Content-Type-Options: nosniff'
        "Content-Security-Policy: default-src 'self'; img-src data:; frame-ancestors $ancestors; frame-src $children; style-src 'unsafe-inline'; media-src 'self' blob:"
        if (!$Streaming) { "Content-Length: $($bytes.Length)" }
    )
    $head = [Text.Encoding]::ASCII.GetBytes(($lines -join "`r`n")+"`r`n`r`n")
    $stream = $Client.GetStream()
    $stream.Write($head,0,$head.Length)
    if ($bytes.Length) { $stream.Write($bytes,0,$bytes.Length) }
}

function Confirm-StressPeer($s,[ipaddress]$Remote,$Route) {
    # Recheck even sockets accepted before another browser completed pairing.
    if ($s.PeerIP) {
        if ($s.PeerIP -ne $Remote.ToString()) { throw 'Different receiver' }
        return
    }
    if (!$s.Pair -or $s.Result -or $s.Clock.ElapsedMilliseconds -ge 300000) { throw 'Pairing expired' }
    if ($Route -notin 'JoinPage','Keypad','POST join','Page','GET app','GET scene','POST pair') { throw 'Pair first' }
    Assert-LanPeer $Remote $s.Link
    if ([string](Get-StressAddress $s.Link $Remote) -ne $s.PcIP) { throw 'Wrong interface' }
    # A link preview or prefetch must not claim the session. Only the receiver
    # script's same-origin POST binds the observed socket address.
    if ($Route -eq 'POST pair') { $s.PeerIP=$Remote.ToString() }
}

function Join-StressReceiver($s,[ipaddress]$Remote,[string]$Code) {
    Confirm-StressPeer $s $Remote 'POST join'
    # One guess budget across all sockets. The QR link remains usable.
    if ($s.PeerIP -or !$s.Attempts) { return 'locked' }
    if ($Code -cnotmatch '\A[0-9]{3}\z' -or $Code -cne $s.Pin) {
        $s.Attempts--
        if (!$s.Attempts) { return 'locked' }
        return 'wrong'
    }
    $s.PeerIP=$Remote.ToString()
    return "/$($s.ReceiverKey)"
}

function Invoke-StressRequest($Client,$Request,$Session) {
    $s = $Session
    $local = $Client.Client.LocalEndPoint.Address.Equals([ipaddress]::Loopback)
    if (!$local -and $s.Pair -and $Request.Route -in 'JoinPage','Keypad','POST join') {
        $remote=$Client.Client.RemoteEndPoint.Address
        if ($Request.Route -eq 'POST join') {
            Send-StressReply $Client (Join-StressReceiver $s $remote $Request.Body)
        } else {
            Confirm-StressPeer $s $remote $Request.Route
            if ($Request.Route -eq 'JoinPage') { Send-StressReply $Client $s.JoinPage 'text/html; charset=utf-8' }
            else { Send-StressReply $Client $s.Keypad 'application/javascript; charset=utf-8' }
        }
        return
    }
    $sender = $local -and $Request.Key -ceq $s.SenderKey
    if (!$sender -and ($Request.Key -cne $s.ReceiverKey -or ($local -ne $s.Preview))) { throw 'Unknown session' }
    if (!$local) { Confirm-StressPeer $s $Client.Client.RemoteEndPoint.Address $Request.Route }
    $role = if ($sender) { 'send' } else { 'receive' }
    $reply = ''
    $type = 'text/plain'
    $body = $Request.Body
    switch ($Request.Route) {
        'Page' {
            $type = 'text/html; charset=utf-8'
            $peer = if ($sender) { $s.PeerIP } else { $s.PcIP }
            $qr=if ($sender -and !$s.Preview) { '<script src="qr"></script>' } else { '' }
            $pin=if ($sender -and !$s.PeerIP) { $s.Pin }
            $reply = $s.Page.Replace('@PIN@',[string]$pin).Replace('@QR@',$qr).Replace('@PAIR@',[string]$s.Pair).Replace('@KEY@',$Request.Key).Replace('@URL@',$s.ReceiverUrl).Replace('@PEER@',$peer).Replace('@ROLE@',$role).Replace('@TARGET@',($s.Targets -join ',')).Replace('@STEAMVR@',[string]$s.SteamVR).Replace('@SECONDS@',[string]$s.Seconds).Replace('@KIND@',$s.Kind)
        }
        'GET qr' {
            if (!$sender) { throw 'Sender only' }
            $type='application/javascript'; $reply=$s.QR
        }
        'POST pair' {
            if ($sender -or !$s.Pair -or $s.Result -or $s.Started) { throw 'Invalid pairing' }
            $reply='Paired'
        }
        'GET peer' {
            if (!$sender -or !$s.PeerIP) { throw 'No paired receiver' }
            $reply=$s.PeerIP
        }
        'GET app' { $type = 'application/javascript'; $reply = $s.App }
        'GET scene' { $type = 'application/javascript'; $reply = $s.Scene }
        'GET state' {
            $reply = @{
                Started=$s.Started; Result=$s.Result; Count=$s.Samples.Count
                Stages=$s.Stages; ReceiverWake=$s.ReceiverWake
                Ping=if ($s.Pings.Count) { $s.Pings[-1] }
                Latest=if ($s.Samples.Count) { $s.Samples[-1] }
                Stale=if ($s.Started) { $s.Clock.ElapsedMilliseconds - $s.LastSample -gt 4500 }
            } | ConvertTo-Json -Compress -Depth 6
        }
        'POST wake' {
            if ($body -cnotin 'active','unsupported','denied','released','hidden','frozen','visible') { throw 'Invalid wake status' }
            if ($sender) { $s.SenderWake = $body } else { $s.ReceiverWake = $body }
            if ($sender -and $body -in 'hidden','frozen') { $s.SenderHidden = $true }
        }
        'GET offer' { if (!$sender) { $reply = $s.Offer } }
        'GET answer' { if ($sender) { $reply = $s.Answer } }
        'POST offer' {
            if (!$sender -or $s.Offer -or !$body) { throw 'Invalid offer' }
            $s.Offer = $body
        }
        'POST answer' {
            if ($sender -or !$s.Offer -or $s.Answer -or !$body) { throw 'Invalid answer' }
            $s.Answer = $body
        }
        'POST start' {
            if ($sender -or !$s.Answer -or $s.Started -or $s.Result) { throw 'Invalid start' }
            $s.StartedAt = [datetime]::Now
            $s.Started = $true
            $s.StartMs = $s.Clock.ElapsedMilliseconds
            $s.LastSample = $s.StartMs
            $s.Log = [IO.StreamWriter]::new([IO.File]::Open($s.Path,'CreateNew','Write','Read'))
            $s.Log.AutoFlush = $true
            $s.Log.WriteLine($StressColumns)
        }
        'GET fill' {
            if ($sender -or !$s.Started -or $s.Fill -or $s.Result) { throw 'Invalid load' }
            Send-StressReply $Client '' 'application/octet-stream' $true
            $s.Fill = $Client
            $s.FillTick = $s.Clock.ElapsedMilliseconds
            return
        }
        'POST sample' {
            if ($sender -or !$s.Started -or $s.Result -or $body.Length -gt 512) { throw 'Invalid sample' }
            $row = ConvertTo-StressSample (ConvertFrom-Json -InputObject $body -Depth 2 -AsHashtable)
            $now = $s.Clock.ElapsedMilliseconds
            if ($s.Samples.Count -and $now - $s.LastSample -lt 100) { throw 'Unexpected sample rate' }
            $s.LastSample = $now
            Write-StressSample $s $row
            # Subtract measured RTP payload from the aggregate load target.
            $s.FillRate = [math]::Max(0.0, $s.Target*125.0 - $row.MediaBytes/$row.Ms)
        }
        'POST finish' {
            if ($sender -or !$s.Started) { throw 'Invalid finish' }
            $done = $s.Clock.ElapsedMilliseconds - $s.StartMs -ge ($s.Seconds*1000 - 100)
            Close-StressRun $s $done
            $reply = $s.Result | ConvertTo-Json -Compress -Depth 5
        }
        'POST stop' {
            $reason = if ($body -ceq 'failed') { Get-StressInterruption $s 'Browser stream failed.' } else { 'Stopped by user.' }
            Close-StressRun $s $false $reason
            $reply = $s.Result | ConvertTo-Json -Compress -Depth 5
        }
        default { throw 'Unknown route' }
    }
    Send-StressReply $Client $reply $type
}

function Send-StressFill($Session) {
    $s = $Session
    if (!$s.Fill) { return }
    $now = $s.Clock.ElapsedMilliseconds
    $s.Credit = [math]::Min($s.FillRate*80.0, $s.Credit + ($now-$s.FillTick)*$s.FillRate)
    $s.FillTick = $now
    if ($s.Write) {
        if (!$s.Write.IsCompleted) { return }
        $s.Write.GetAwaiter().GetResult() | Out-Null
        $s.Write = $null
    }
    $bytes = [int][math]::Min([double]$s.Padding.Length,[double]$s.Credit)
    if ($bytes -ge 1024) {
        $s.Credit -= $bytes
        $s.Write = $s.Fill.GetStream().WriteAsync($s.Padding,0,$bytes)
    }
}
