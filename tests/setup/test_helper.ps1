# Talks to detour-helper.ps1 the way a browser does (length-prefixed JSON over stdin/stdout)
# against a sandbox install on ports 26420+, with the stand-in NordVPN API. Downloads the
# pinned wireproxy and Tor into the sandbox. Nothing outside %TEMP%\detour-tests is touched.
param(
    [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$Sandbox = (Join-Path $env:TEMP 'detour-tests\helper'),
    [int]$MockPort = 18777,
    [int]$FirstPort = 26420
)

$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $results.Add(@{ Name = $Name; Ok = $Ok })
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0}  {1}{2}" -f $tag, $Name, $(if ($Detail) { "  [$Detail]" } else { '' }))
}

$key = 'td0onzPFO7fkAvAAWy9D5pySyNa9rrAbBhFEiL7I5G8='
function New-Config([string]$Endpoint) {
    @"
[Interface]
PrivateKey = $key
Address = 10.2.0.2/32
DNS = 10.2.0.1
PostUp = calc.exe

[Peer]
PublicKey = oRcXzehVdTka0vN2uhBAQJr2y9cvjzdxgT68Iv/iPGM=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = $Endpoint
"@
}

# A sandbox install (just the setup folder, as Install Detour.cmd copies it) and a stand-in
# Downloads folder next to it.
$Downloads = "$Sandbox-downloads"
foreach ($dir in $Sandbox, $Downloads) { if (Test-Path $dir) { Remove-Item $dir -Recurse -Force } }
New-Item -ItemType Directory -Force -Path (Join-Path $Sandbox 'setup'), $Downloads | Out-Null
Copy-Item (Join-Path $Root 'setup\*') (Join-Path $Sandbox 'setup') -Recurse

$PowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
# .NET's Process.StandardInput starts with a byte-order mark when the console's input encoding
# has one. Browsers send no such thing (and the helper rightly rejects it), so turn it off.
[Console]::InputEncoding = New-Object Text.UTF8Encoding $false
function Start-Helper([switch]$AsBrowser) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    if ($AsBrowser) {
        # Exactly how Chromium starts a native messaging host on Windows.
        $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $psi.Arguments = "/d /c `"`"$Sandbox\setup\detour-helper.cmd`" chrome-extension://miikagepjppgohmcaaacildfndpmhooa/ --parent-window=0`""
    } else {
        $psi.FileName = $PowerShell
        $psi.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Sandbox\setup\detour-helper.ps1`" -FirstPort $FirstPort -NordApi http://127.0.0.1:$MockPort"
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $script:stderr = $p.StandardError.ReadToEndAsync()
    return $p
}

function Send-Raw($Proc, [byte[]]$Bytes) {
    $stream = $Proc.StandardInput.BaseStream
    $stream.Write($Bytes, 0, $Bytes.Length)
    $stream.Flush()
}

function Send-Request($Proc, $Message) {
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Message -Compress -Depth 5))
    Send-Raw $Proc ([BitConverter]::GetBytes([int32]$bytes.Length) + $bytes)
}

function Read-Exact($Stream, [int]$Count, [int]$Seconds) {
    $buffer = New-Object byte[] $Count
    $offset = 0
    while ($offset -lt $Count) {
        $task = $Stream.ReadAsync($buffer, $offset, $Count - $offset)
        if (-not $task.Wait($Seconds * 1000)) { throw "No reply within $Seconds seconds." }
        if ($task.Result -le 0) { return $null }
        $offset += $task.Result
    }
    return , $buffer
}

# Returns @{ Json; Data } for the next reply, or $null if the helper closed its output.
function Read-Reply($Proc, [int]$Seconds = 180) {
    $stream = $Proc.StandardOutput.BaseStream
    $header = Read-Exact $stream 4 $Seconds
    if ($null -eq $header) { return $null }
    $length = [BitConverter]::ToInt32($header, 0)
    if ($length -le 0 -or $length -gt 1MB) { throw "Garbled reply (length $length): the helper wrote something else to stdout." }
    $json = [Text.Encoding]::UTF8.GetString((Read-Exact $stream $length $Seconds))
    return @{ Json = $json; Data = ($json | ConvertFrom-Json) }
}

function Ask($Proc, $Message, [int]$Seconds = 180) {
    Send-Request $Proc $Message
    return Read-Reply $Proc $Seconds
}

function Stop-SandboxExits {
    # Processes report long paths, while %TEMP% may be a short (8.3) one, so compare long forms.
    $prefix = (New-Object -ComObject Shell.Application).NameSpace($Sandbox).Self.Path.TrimEnd('\') + '\'
    Get-CimInstance Win32_Process -Filter "Name = 'wireproxy.exe' OR Name = 'tor.exe'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 500
}

try {
    # --- started the way a browser starts it
    $p = Start-Helper -AsBrowser
    $r = Ask $p @{ cmd = 'hello' } 60
    Check 'started through detour-helper.cmd, it answers hello with nothing else on stdout' ($r -and $r.Data.ok -and $r.Data.version -eq '1.2.0' -and $r.Data.maxExits -eq 8 -and @($r.Data.exits).Count -eq 0) $(if ($r) { $r.Json } else { $script:stderr.Result })
    $p.StandardInput.Close()
    Check 'it exits when the browser closes the connection' ($p.WaitForExit(15000))

    # --- one session with several requests (as connectNative would send them)
    $p = Start-Helper
    $r = Ask $p @{ cmd = 'hello'; id = 'abc' } 60
    Check 'replies carry the request id' ($r.Data.id -eq 'abc')

    $r = Ask $p @{ cmd = 'add-text'; name = 'JP-FREE#3'; text = (New-Config '192.0.2.10:51820'); provider = 'proton'; country = 'JP' }
    $added = @($r.Data.added)
    Check 'add-text makes exit 1 for the chosen country' ($r.Data.ok -and $added.Count -eq 1 -and $added[0].n -eq 1 -and $added[0].port -eq $FirstPort -and $added[0].country -eq 'JP' -and $added[0].label -eq 'Proton VPN JP-FREE#3') $r.Json
    Check '...and starts it' ($added.Count -and $added[0].running -and (New-Object Net.Sockets.TcpClient).ConnectAsync('127.0.0.1', $FirstPort).Wait(2000))
    Check '...without its PostUp script line' ((Get-Content -Raw "$Sandbox\exits\1\wireguard.conf") -notmatch 'PostUp|calc')
    Check 'replies never contain the private key' ($r.Json -notmatch [regex]::Escape($key))

    $r = Ask $p @{ cmd = 'add-text'; name = 'again'; text = (New-Config '192.0.2.10:51820'); provider = 'proton' }
    Check 'the same file twice is not added again, and the note says why' ($r.Data.ok -and @($r.Data.added).Count -eq 0 -and (@($r.Data.notes | ForEach-Object text) -join ' ') -match 'already exit 1') $r.Json

    $download = Join-Path $Downloads 'us-nyc-wg-001.conf'
    Set-Content -LiteralPath $download -Value (New-Config '192.0.2.11:51820')
    $r = Ask $p @{ cmd = 'add-file'; path = $download; provider = 'mullvad'; country = 'US' }
    Check 'add-file picks up a downloaded .conf as exit 2' ($r.Data.ok -and @($r.Data.added).Count -eq 1 -and @($r.Data.added)[0].n -eq 2 -and @($r.Data.added)[0].label -eq 'Mullvad us-nyc-wg-001') $r.Json

    $r = Ask $p @{ cmd = 'add-file'; path = "$Sandbox\exits\1\wireguard.conf" }
    Check "add-file refuses files inside Detour's own folder" (-not $r.Data.ok -and $r.Data.error -match 'own folder') $r.Json
    $longSandbox = (New-Object -ComObject Shell.Application).NameSpace($Sandbox).Self.Path
    $r2 = Ask $p @{ cmd = 'add-file'; path = "$longSandbox\exits\1\wireguard.conf" }
    Check '...whether the path is given in short (8.3) or long form' ($longSandbox -ne $Sandbox -and -not $r2.Data.ok -and $r2.Data.error -match 'own folder') "$Sandbox / $longSandbox"
    Set-Content -LiteralPath (Join-Path $Downloads 'notes.txt') -Value 'hello'
    $r = Ask $p @{ cmd = 'add-file'; path = (Join-Path $Downloads 'notes.txt') }
    Check 'add-file refuses anything but .conf and .zip' (-not $r.Data.ok -and $r.Data.error -match 'WireGuard') $r.Json
    $r = Ask $p @{ cmd = 'add-file'; path = '\\server\share\x.conf' }
    Check 'add-file refuses network paths' (-not $r.Data.ok -and $r.Data.error -match 'this PC') $r.Json
    $r = Ask $p @{ cmd = 'add-file'; path = 'relative.conf' }
    Check 'add-file refuses relative paths' (-not $r.Data.ok) $r.Json

    $r = Ask $p @{ cmd = 'nord-countries' }
    Check 'nord-countries lists codes and names' ($r.Data.ok -and (@($r.Data.countries | ForEach-Object code) -join ',') -eq 'US,NL') $r.Json
    $r = Ask $p @{ cmd = 'add-nord'; token = 'test-token-123'; country = 'NL'; count = 2 }
    $nord = @($r.Data.added)
    Check 'add-nord makes 2 Netherlands exits from a token' ($r.Data.ok -and $nord.Count -eq 2 -and @($nord | Where-Object { $_.country -eq 'NL' -and $_.provider -eq 'nordvpn' }).Count -eq 2) $r.Json
    $r = Ask $p @{ cmd = 'add-nord'; token = 'wrong-token-456'; country = 'NL'; count = 1 }
    Check 'add-nord with a bad token gives a clear error' (-not $r.Data.ok -and $r.Data.error -match 'did not accept') $r.Json
    $r = Ask $p @{ cmd = 'add-nord'; token = 'bad token; calc'; country = 'NL' }
    Check 'add-nord refuses a token with odd characters before using it' (-not $r.Data.ok -and $r.Data.error -match 'access token') $r.Json

    $r = Ask $p @{ cmd = 'add-tor'; country = 'US' } 300
    $tor = @($r.Data.added)
    $torrc = if ($tor.Count) { Get-Content -Raw "$Sandbox\exits\$($tor[0].n)\torrc" } else { '' }
    Check 'add-tor makes a Tor exit that only leaves from the chosen country' ($r.Data.ok -and $tor.Count -eq 1 -and $tor[0].country -eq 'US' -and $torrc -match 'ExitNodes \{us\}' -and $torrc -match 'StrictNodes 1') $r.Json
    $r = Ask $p @{ cmd = 'add-tor'; country = 'US' }
    Check 'only one Tor exit per country' ($r.Data.ok -and @($r.Data.added).Count -eq 0) $r.Json

    $launcher = Get-Content -Raw "$Sandbox\start-exits.vbs"
    Check 'the launcher can start a single exit, and still logs nothing' ($launcher -match 'If only = "" Or only = "2" Then' -and $launcher -notmatch '>|\.log')

    $r = Ask $p @{ cmd = 'remove'; n = 2 }
    Check 'remove stops exit 2 and deletes its folder' ($r.Data.ok -and -not (@($r.Data.exits) | Where-Object { $_.n -eq 2 }) -and -not (Test-Path "$Sandbox\exits\2") -and -not (New-Object Net.Sockets.TcpClient).ConnectAsync('127.0.0.1', $FirstPort + 1).Wait(1000)) $r.Json
    Check '...and leaves exit 1 running' ((New-Object Net.Sockets.TcpClient).ConnectAsync('127.0.0.1', $FirstPort).Wait(1000))
    $r = Ask $p @{ cmd = 'remove'; n = 7 }
    Check 'removing an exit that does not exist is an error' (-not $r.Data.ok) $r.Json
    $r = Ask $p @{ cmd = 'restart'; n = 1 }
    Check 'restart brings exit 1 back' ($r.Data.ok -and @($r.Data.exits | Where-Object { $_.n -eq 1 -and $_.running }).Count -eq 1) $r.Json
    $r = Ask $p @{ cmd = 'run'; command = 'calc.exe' }
    Check 'unknown requests are refused' (-not $r.Data.ok) $r.Json

    Send-Raw $p ([BitConverter]::GetBytes([int32]0x7FFFFFFF))
    $r = Read-Reply $p 30
    Check 'a garbled message gets an error and the helper stops' ($r -and -not $r.Data.ok -and $p.WaitForExit(15000)) $(if ($r) { $r.Json } else { '' })
} finally {
    Stop-SandboxExits
}

$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ''
Write-Host "$($results.Count - $failed)/$($results.Count) helper checks passed"
Start-Sleep -Milliseconds 500
Remove-Item $Sandbox, $Downloads -Recurse -Force -ErrorAction SilentlyContinue
if ($failed) { exit 1 }
