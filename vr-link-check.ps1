#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [ValidateSet('watch','report','load','stress','monitor','wired','ui')][string]$Mode='ui',
    [ipaddress]$Headset,
    [ValidateRange(1,60000)][int]$HighMs=50,
    [ValidateRange(0,86400)][int]$Seconds=0,
    [datetime]$To=[datetime]::Now,
    [datetime]$From=$To.AddHours(-12),
    [Alias('-share')][switch]$Share,
    [ipaddress]$Target,
    [Alias('Bitrate')][ValidateRange(5,250)][int]$Mbps=75,
    [ValidateRange(1024,65535)][int]$Port=8787,
    [switch]$Preview,
    [switch]$Pair,
    [switch]$Sweep,
    [ValidateRange(1,1440)][int]$Minutes=1,
    [string]$DataDir=(Join-Path $PSScriptRoot 'data'),
    [string]$LogDir,
    [string]$PimaxLogDir,
    [Parameter(ValueFromRemainingArguments)][string[]]$Extra
)
$ErrorActionPreference = 'Stop'
foreach ($arg in $Extra) {
    if ($arg -ne '--share') { throw 'Unexpected argument. See README.md for usage.' }
    $Share = $true
}
if (!$IsWindows) { throw 'vr-link-check requires Windows and PowerShell 7.' }
foreach ($source in 'SteamLink','Windows','Measurements','Analysis','Report','StressMetrics') {
    . "$PSScriptRoot/lib/$source.ps1"
}
function Resolve-LocalDirectory([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path,$PWD.ProviderPath)
    if ($full -notmatch '^[a-z]:[\\/]' -or [IO.DriveInfo]::new($full.Substring(0,3)).DriveType -eq 'Network') {
        throw 'Choose a local directory.'
    }
    $full
}
$DataDir = Resolve-LocalDirectory $DataDir
if ($Preview -and $Mode -ne 'stress') { throw '-Preview applies to stress only.' }
if ($Pair -and ($Mode -ne 'stress' -or $Preview -or $Headset)) {
    throw 'Use stress -Pair without -Preview or -Headset.'
}
if ($Sweep -and ($Mode -ne 'stress' -or $PSBoundParameters.ContainsKey('Mbps'))) {
    throw 'Use -Sweep with stress only, without -Mbps or -Bitrate.'
}
# A bare stress command opens the guide. Keep explicit test options on the CLI.
if ($Mode -eq 'ui' -or ($Mode -eq 'stress' -and $PSBoundParameters.Count -eq 1)) {
    . "$PSScriptRoot/lib/Launcher.ps1"
    Start-LinkLauncher $DataDir $Port
    return
}
if ($Mode -eq 'wired' -and $Headset) { throw 'Wired monitoring needs no -Headset address.' }
if ($PimaxLogDir) {
    if ($Mode -ne 'wired') { throw '-PimaxLogDir applies to wired only.' }
    $PimaxLogDir=Resolve-LocalDirectory $PimaxLogDir
}
$link = if (!$Preview -and $Mode -ne 'wired') { Get-DefaultLink }
if ($Mode -eq 'report') {
    if ($From -ge $To) { throw '-From must precede -To.' }
    if (!$LogDir) { $LogDir = Find-SteamLogs }
    if ($LogDir) { $LogDir = Resolve-LocalDirectory $LogDir }
    $stream = Read-SteamLink $LogDir $From $To
    $history = Get-LinkHistory (Get-WindowsHistory)
    $measurements = Read-Measurements $DataDir $From $To
    $adapter = Get-AdapterInfo $link
    Format-LinkReport $From $To $stream $history $measurements $adapter -Share:$Share
} else {
    if ($Share) { throw '--share applies to report only.' }
    if ($Mode -eq 'stress') {
        if ($Seconds -and $PSBoundParameters.ContainsKey('Minutes')) { throw 'Choose -Seconds or -Minutes.' }
        if ($Sweep -and !$Seconds -and !$PSBoundParameters.ContainsKey('Minutes')) { $Minutes = 2 }
        if (!$Seconds) { $Seconds = $Minutes * 60 }
        if ($Sweep -and $Seconds -gt 17280) { throw 'Sweep duration must be at most 24 hours in total.' }
        if ($Seconds -lt 5) { throw 'Use at least 5 seconds for stress.' }
        if (!$Preview -and !$link) { throw 'No unambiguous IPv4 default gateway found.' }
        . "$PSScriptRoot/lib/Stress.ps1"
        $targets = if ($Sweep) { 50,100,150,200,250 } else { $Mbps }
        Start-LinkStress $link $Headset $DataDir $targets $Seconds $Port $Preview $HighMs -Pair:$Pair
        return
    }
    if (!$link -and $Mode -ne 'wired') { throw 'No unambiguous IPv4 default gateway found.' }
    if ($Mode -in 'monitor','wired') {
        if ($PSBoundParameters.ContainsKey('Minutes')) {
            if ($Seconds) { throw 'Choose -Seconds or -Minutes.' }
            $Seconds=$Minutes*60
        }
        if (!$LogDir) { $LogDir=Find-SteamLogs }
        if ($LogDir) { $LogDir=Resolve-LocalDirectory $LogDir }
        . "$PSScriptRoot/lib/Monitor.ps1"
        Start-VrMonitor $link $Headset $DataDir $LogDir $Seconds $HighMs $Port -Wired:($Mode -eq 'wired') -PimaxLogDir $PimaxLogDir
        return
    }
    if ($Mode -eq 'watch') { Start-LinkWatch $link $Headset $DataDir $HighMs $Seconds }
    else { Start-LinkLoad $link $Target $DataDir $Minutes }
}
