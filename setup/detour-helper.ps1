<#
.SYNOPSIS
    Detour's Windows helper: lets the Detour extension add, start and remove exits.

.DESCRIPTION
    Browsers start this through native messaging, and only for the Detour extension (Detour
    setup registers it with that extension's ID). The extension sends one small JSON request at
    a time on stdin and gets the answer on stdout. Each request names one of the actions below;
    the work is done by the same code as Detour setup, which this script loads from
    detour-setup.ps1 next to it.

    The helper never runs anything it is sent, only reads WireGuard .conf/.zip files it is
    pointed at (it never sends their contents back), and never sends back private keys.

    Requests: hello, add-file {path, provider, country}, add-text {name, text, provider, country},
    add-nord {token, country, count}, nord-countries, add-tor {country}, remove {n}, restart {n}.
#>
[CmdletBinding()]
param(
    # For automated tests only (browsers start the helper without any options).
    [ValidateRange(1024, 65000)][int]$FirstPort = 25344,
    [string]$NordApi = 'https://api.nordvpn.com'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$InformationPreference = 'SilentlyContinue'

# The browser reads stdout as messages, so the helper writes to the raw stream itself, and the
# main loop below runs with its ordinary output thrown away: a stray line there would garble
# the next message.
$script:In = [Console]::OpenStandardInput()
$script:Out = [Console]::OpenStandardOutput()

$InstallDir = Split-Path -Parent $PSScriptRoot
# Browsers start the helper without options, so it uses the ports this install was made with.
if (-not $PSBoundParameters.ContainsKey('FirstPort')) {
    try {
        $saved = ([IO.File]::ReadAllText((Join-Path $InstallDir 'detour.json')) | ConvertFrom-Json).firstPort
        if ([int]$saved -ge 1024 -and [int]$saved -le 65000) { $FirstPort = [int]$saved }
    } catch { }
}
. (Join-Path $PSScriptRoot 'detour-setup.ps1') -InstallDir $InstallDir -FirstPort $FirstPort -NordApi $NordApi -NoBrowser -Yes

$MaxMessageBytes = 1MB
# Anything shaped like a WireGuard key is blanked out of replies, whatever produced it.
$KeyLike = '[A-Za-z0-9+/]{42}[AEIMQUYcgkosw480]='

# Detour setup's progress messages become notes in the reply instead of console output.
$script:Notes = New-Object System.Collections.Generic.List[object]
function Write-Host { }
function Write-Title([string]$Text) { }
function Write-Step([string]$Text) { }
function Write-Ok([string]$Text) { $script:Notes.Add([ordered]@{ tone = 'ok'; text = $Text }) }
function Write-Warn([string]$Text) { $script:Notes.Add([ordered]@{ tone = 'warn'; text = $Text }) }
function Write-Info([string]$Text) { $script:Notes.Add([ordered]@{ tone = 'info'; text = $Text }) }

# ------------------------------------------------------------------------------ messages

function Read-Bytes([int]$Count) {
    $buffer = New-Object byte[] $Count
    $offset = 0
    while ($offset -lt $Count) {
        $read = $script:In.Read($buffer, $offset, $Count - $offset)
        if ($read -le 0) { return $null }
        $offset += $read
    }
    return , $buffer
}

# Returns the next request, or $null once the browser has closed the connection.
function Read-Message {
    $header = Read-Bytes 4
    if ($null -eq $header) { return $null }
    $length = [BitConverter]::ToInt32($header, 0)
    if ($length -le 0 -or $length -gt $MaxMessageBytes) { throw 'Message too large.' }
    $body = Read-Bytes $length
    if ($null -eq $body) { return $null }
    $request = [Text.Encoding]::UTF8.GetString($body) | ConvertFrom-Json
    if ($request -isnot [Management.Automation.PSCustomObject]) { throw 'Expected a JSON object.' }
    return $request
}

function Send-Message($Value) {
    $json = (ConvertTo-Json -InputObject $Value -Depth 6 -Compress) -replace $KeyLike, '[key]'
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $script:Out.Write([BitConverter]::GetBytes([int32]$bytes.Length), 0, 4)
    $script:Out.Write($bytes, 0, $bytes.Length)
    $script:Out.Flush()
}

# ------------------------------------------------------------------------------ checking requests

function Get-Provider($Value) {
    $key = ([string]$Value).ToLowerInvariant()
    if ($Providers.Contains($key) -and $key -ne 'tor') { return $key }
    return 'other'
}

function Get-Country($Value) {
    $code = ([string]$Value).ToUpperInvariant()
    if ($code -match '^[A-Z]{2}$' -and $code -ne 'T1') { return $code }
    return ''
}

function Get-ExitNumber($Value) {
    $n = 0
    if (-not [int]::TryParse([string]$Value, [ref]$n) -or $n -lt 1 -or $n -gt $MaxExits) { throw 'No such exit.' }
    return $n
}

# A WireGuard file the browser downloaded: a .conf or .zip on this PC, outside Detour's folder.
function Get-ConfigFile([string]$Path) {
    if (-not $Path -or $Path.StartsWith('\\') -or -not [IO.Path]::IsPathRooted($Path)) { throw 'Detour can only read files on this PC.' }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -isnot [IO.FileInfo]) { throw "Couldn't find that file. Was it moved or deleted?" }
    if ($item.Extension -notin '.conf', '.zip') { throw "That isn't a WireGuard file. Look for a .conf file (or a .zip of them)." }
    if (Test-InFolder $item.FullName $InstallDir) { throw "That file is inside Detour's own folder." }
    return $item
}

# ------------------------------------------------------------------------------ actions

function Get-ExitList($Manifest) {
    $processes = Get-OurProcesses
    @($Manifest.exits | Sort-Object { [int]$_.n } | ForEach-Object {
            [ordered]@{
                n        = [int]$_.n
                port     = [int](Get-ExitPort $_.n)
                kind     = [string]$_.kind
                provider = [string]$_.provider
                label    = [string]$_.label
                country  = [string]$_.country
                running  = @(Get-ExitProcess $_.n $processes).Count -gt 0
            }
        })
}

# Saves, starts the new exits (the others keep running) and describes the result.
function Complete-Request($Manifest, $Result) {
    $added = @($Result.Added | Where-Object { $_ } | ForEach-Object { [int]$_ })
    Save-Manifest $Manifest
    Set-Autostart $Manifest
    if ($added.Count) { Start-Exits $Manifest $added }
    $exits = @(Get-ExitList $Manifest)
    return [ordered]@{ ok = $true; added = @($exits | Where-Object { $added -contains $_.n }); exits = $exits }
}

function Invoke-Request($Request) {
    $manifest = Read-Manifest
    switch ([string]$Request.cmd) {
        'hello' {
            return [ordered]@{
                ok = $true; version = $DetourVersion; maxExits = $MaxExits; exits = @(Get-ExitList $manifest)
                wireproxy = (Test-Path -LiteralPath $WireproxyExe); tor = (Test-Path -LiteralPath $TorExe)
            }
        }
        'add-file' {
            $file = Get-ConfigFile ([string]$Request.path)
            $result = Add-ExitsFromFiles $manifest @($file) (Get-Provider $Request.provider) (Get-Country $Request.country)
            return Complete-Request $manifest $result
        }
        'add-text' {
            $text = [string]$Request.text
            if ($text.Length -gt 64KB) { throw "That's too big to be a WireGuard file." }
            $name = (([string]$Request.name) -replace '[^A-Za-z0-9 ._#()+-]', '').Trim()
            if ($name.Length -gt 60) { $name = $name.Substring(0, 60) }
            if (-not $name) { $name = 'WireGuard' }
            $n = Add-WireGuardExit $manifest @{ Name = $name; Text = $text } (Get-Provider $Request.provider) (Get-Country $Request.country)
            return Complete-Request $manifest @{ Added = @($n) }
        }
        'add-nord' {
            $country = Get-Country $Request.country
            if (-not $country) { throw 'Choose a country for the NordVPN servers.' }
            $count = 2
            if ([int]::TryParse([string]$Request.count, [ref]$count)) { $count = [Math]::Max(1, [Math]::Min(3, $count)) } else { $count = 2 }
            $token = ([string]$Request.token).Trim()
            $Request.token = $null
            if ($token -notmatch '^[A-Za-z0-9._-]{8,512}$') { throw "That doesn't look like a NordVPN access token." }
            try { $result = Add-NordExitsWith $manifest $token $country $count } finally { $token = $null }
            return Complete-Request $manifest $result
        }
        'nord-countries' {
            return [ordered]@{ ok = $true; countries = @(Get-NordCountries | ForEach-Object { [ordered]@{ code = ([string]$_.code).ToUpperInvariant(); name = [string]$_.name } }) }
        }
        'add-tor' {
            $result = Add-TorExit $manifest (Get-Country $Request.country)
            return Complete-Request $manifest $result
        }
        'remove' {
            $n = Get-ExitNumber $Request.n
            if (-not @($manifest.exits | Where-Object { [int]$_.n -eq $n }).Count) { throw "There's no exit $n on this PC." }
            Remove-ExitNumber $manifest $n
            return [ordered]@{ ok = $true; exits = @(Get-ExitList $manifest) }
        }
        'restart' {
            $n = Get-ExitNumber $Request.n
            if (-not @($manifest.exits | Where-Object { [int]$_.n -eq $n }).Count) { throw "There's no exit $n on this PC." }
            Start-Exits $manifest @($n)
            return [ordered]@{ ok = $true; exits = @(Get-ExitList $manifest) }
        }
        default { throw "Detour's helper doesn't know how to do that. Is it older than the extension? Run Install Detour.cmd again." }
    }
}

# One request at a time, also across helpers started by different browser windows.
function Invoke-Helper {
    while ($true) {
        try {
            $request = Read-Message
        } catch {
            Send-Message ([ordered]@{ ok = $false; error = "Detour's helper couldn't read that request." })
            return
        }
        if ($null -eq $request) { return }
        $script:Notes.Clear()
        $mutex = New-Object Threading.Mutex($false, 'Local\DetourHelper')
        $locked = $false
        try {
            try { $locked = $mutex.WaitOne(180000) } catch [Threading.AbandonedMutexException] { $locked = $true }
            if (-not $locked) { throw 'Detour is still busy with an earlier change. Try again in a moment.' }
            $reply = Invoke-Request $request
        } catch {
            $reply = [ordered]@{ ok = $false; error = $_.Exception.Message }
        } finally {
            if ($locked) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
        if ($request.id) { $reply.id = [string]$request.id }
        # (ToArray, not @(): Windows PowerShell 5.1 trips over @() around this kind of list.)
        $reply.notes = $script:Notes.ToArray()
        Send-Message $reply
    }
}

Invoke-Helper | Out-Null
