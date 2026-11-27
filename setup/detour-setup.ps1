<#
.SYNOPSIS
    Detour setup for Windows: installs Detour and manages its exits.

.DESCRIPTION
    An exit is a private connection to another country that only the Detour browser extension
    uses: a server from your VPN (run by wireproxy, a small WireGuard client) or Tor. Each exit
    listens on 127.0.0.1, so only this PC can use it: exit 1 on port 25344, exit 2 on 25345 and
    so on. The rest of your PC keeps its normal connection, and your VPN app doesn't need to be
    connected.

    Installing also registers Detour's helper (detour-helper.ps1) with your browsers, so the
    extension's settings page can add, start and remove exits itself. Only the Detour extension
    may use the helper.

    Run it with no options for a menu. Everything it adds lives in %LOCALAPPDATA%\Detour, plus a
    Start menu entry, an entry in Settings > Apps, and a shortcut in your Startup folder so the
    exits start when you sign in. "Remove Detour" in the menu (or -Uninstall) takes it all away.

    Downloads are pinned: wireproxy and Tor are only installed if their SHA-256 matches the
    value written in this script, which was checked against the projects' own releases (and, for
    Tor, its signing key) when this version of Detour was made.

.PARAMETER Install
    Full install: copy the extension and this setup into %LOCALAPPDATA%\Detour, add the Start
    menu and Settings > Apps entries, register the helper, then show how to add Detour to your
    browser, where its settings page helps you add exits. "Install Detour.cmd" runs this.

.PARAMETER WireGuardConfig
    Add these WireGuard .conf files (or .zip files of them) as exits without asking.

.PARAMETER AddTor
    Add a Tor exit without asking.

.PARAMETER RemoveExit
    Remove the exit with this number.

.PARAMETER Test
    Check every exit and show which country sites see.

.PARAMETER Uninstall
    Stop the exits and remove everything Detour setup added.

.EXAMPLE
    .\detour-setup.ps1
.EXAMPLE
    .\detour-setup.ps1 -WireGuardConfig "$HOME\Downloads\US-FREE-34.conf"
.EXAMPLE
    .\detour-setup.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Install,
    [string[]]$WireGuardConfig,
    [switch]$AddTor,
    [ValidateRange(0, 8)][int]$RemoveExit = 0,
    [switch]$Test,
    [switch]$Uninstall,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Detour'),
    # Don't add the Startup shortcut (start the exits yourself with start-exits.vbs).
    [switch]$NoAutostart,
    # The options below exist for automated tests. -NoShortcuts also leaves the browsers'
    # registration of the helper alone.
    [switch]$NoShortcuts,
    [switch]$NoBrowser,
    [switch]$Yes,
    [ValidateRange(1024, 65000)][int]$FirstPort = 25344,
    [string]$NordApi = 'https://api.nordvpn.com',
    [string]$DownloadsDir
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$DetourVersion = '1.2.0'
$MaxExits = 8

# Pinned downloads. To update: download the new release, check it (for Tor, check the signature
# on sha256sums-signed-build.txt against the Tor Browser Developers key
# EF6E 286D DA85 EA2A 4BA7 DE68 4E2C 6E87 9329 8290), then change these values.
$Wireproxy = @{
    Version = '1.1.3'
    Url     = 'https://github.com/windtf/wireproxy/releases/download/v1.1.3/{0}'
    amd64   = @{ File = 'wireproxy_windows_amd64.tar.gz'; Sha256 = 'BCE041EA9FE0F8A3351301DCBE29CDF6A523BB25CF9C62F17EBB5699A8051D0F'; ExeSha256 = 'B176B561FD8BF15D828FCAB484CFD5B4FB941CB9F61807901CA64B955AF27E1F' }
    x86     = @{ File = 'wireproxy_windows_386.tar.gz'; Sha256 = '512BD0B724EF50125F00B6D7E978009CAA359066AB7F777AE473F734278F326E'; ExeSha256 = '7A616CDBD772638BE1011F6D47070C89C01D7B5252F9B341FDACC0E8C66725B3' }
}
$Tor = @{
    Version = '16.0.1'
    Url     = 'https://archive.torproject.org/tor-package-archive/torbrowser/16.0.1/{0}'
    amd64   = @{ File = 'tor-expert-bundle-windows-x86_64-16.0.1.tar.gz'; Sha256 = '9EED3C3FF1FE43DF034CE360196C9EC95472560D77FF55614D0CD5120EDEA27B'; ExeSha256 = 'DA22856F95EE24F8ACE4AD1AB04ACBD818FD6C3042BC3CF8F1D7CC3FA3EDCB2B' }
    x86     = @{ File = 'tor-expert-bundle-windows-i686-16.0.1.tar.gz'; Sha256 = '4AA4BED8397349612C7DDA0E13697B92F40059763A7158D037BE7BED5429232C'; ExeSha256 = '38618C9F55B22DE9DC5679F9CDF8FA19FF6BAC61BFFA19B8F9EF94D92EF701FA' }
}
$Arch = if ([Environment]::Is64BitOperatingSystem) { 'amd64' } else { 'x86' }

$Bin = Join-Path $InstallDir 'bin'
$WireproxyExe = Join-Path $Bin 'wireproxy.exe'
$TorDir = Join-Path $Bin 'tor'
$TorExe = Join-Path $TorDir 'tor.exe'
$ExitsDir = Join-Path $InstallDir 'exits'
$Launcher = Join-Path $InstallDir 'start-exits.vbs'
$ManifestPath = Join-Path $InstallDir 'detour.json'
$ExtensionDir = Join-Path $InstallDir 'extension'
$SetupDir = Join-Path $InstallDir 'setup'
$StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Detour exits.lnk'
$StartMenuLink = Join-Path ([Environment]::GetFolderPath('Programs')) 'Detour setup.lnk'
$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Detour'
$System32 = Join-Path $env:SystemRoot 'System32'
$Curl = Join-Path $System32 'curl.exe'
$TraceUrl = 'https://www.cloudflare.com/cdn-cgi/trace'

# Native messaging: browsers start the helper for the extensions listed here, and no others.
# The ID comes from the "key" in extension/manifest.json. Add the store IDs once it's published.
$HelperName = 'com.detour.helper'
$ExtensionIds = @('miikagepjppgohmcaaacildfndpmhooa')
# Chrome, Brave, Vivaldi and Opera read Chrome's list; Edge and Chromium have their own.
$HelperKeys = @(
    'HKCU:\Software\Google\Chrome\NativeMessagingHosts',
    'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts',
    'HKCU:\Software\Chromium\NativeMessagingHosts'
)

# Detour 1.0 kept a single proxy in the top folder.
$V1Files = 'wireproxy.exe', 'wireguard.conf', 'wireproxy.conf', 'start-wireproxy.vbs', 'wireproxy.log'
$V1StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Detour proxy (wireproxy).lnk'

$KeyPattern = '^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw480]=$'

$Providers = [ordered]@{
    proton    = @{
        Name  = 'Proton VPN (the free plan works)'
        Short = 'Proton VPN'
        Url   = 'https://account.protonvpn.com/downloads#wireguard-configuration'
        Steps = @(
            'Sign in, then open Downloads > WireGuard configuration.',
            'Type any name, choose Windows, and pick a server in a country where the site is not blocked',
            '(the free plan lists its free servers). Click Create, then Download.'
        )
    }
    mullvad   = @{
        Name  = 'Mullvad'
        Short = 'Mullvad'
        Url   = 'https://mullvad.net/en/account/wireguard-config?platform=windows'
        Steps = @(
            'Log in with your account number and click Generate key.',
            'Pick a country, city and server, then click Download file.'
        )
    }
    nordvpn   = @{ Name = 'NordVPN'; Short = 'NordVPN' }
    surfshark = @{
        Name  = 'Surfshark'
        Short = 'Surfshark'
        Url   = 'https://support.surfshark.com/hc/en-us/articles/6586553044498'
        Steps = @(
            'In your Surfshark account open VPN > Manual setup > Desktop or mobile > WireGuard.',
            'Create a key pair first, then Choose location and click Download next to a server.',
            '(The guide that just opened shows each step.)'
        )
    }
    other     = @{
        Name  = 'Another VPN with WireGuard files (IVPN, Windscribe, AirVPN, CyberGhost...)'
        Short = 'WireGuard'
        Steps = @(
            "On your VPN's website, download a WireGuard configuration (.conf) file",
            'for a server in a country where the site is not blocked.'
        )
    }
    tor       = @{ Name = 'No VPN: use Tor (free, no account, slower)'; Short = 'Tor' }
}

# ------------------------------------------------------------------------------ output

function Write-Title([string]$Text) { Write-Host ''; Write-Host $Text -ForegroundColor White; Write-Host ('-' * $Text.Length) -ForegroundColor DarkGray }
function Write-Step([string]$Text) { Write-Host "-> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text) { Write-Host "   $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "   $Text" -ForegroundColor Yellow }
function Write-Info([string]$Text) { Write-Host "   $Text" }

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

function Test-Interactive {
    if ($Yes) { return $false }
    try { [void][Console]::KeyAvailable; return [Environment]::UserInteractive } catch { return $false }
}

function Read-YesNo([string]$Question, [bool]$Default) {
    if (-not (Test-Interactive)) { return $Default }
    $hint = if ($Default) { '[Y/n]' } else { '[y/N]' }
    while ($true) {
        $answer = (Read-Host "   $Question $hint").Trim().ToLowerInvariant()
        if (-not $answer) { return $Default }
        if ($answer -in 'y', 'yes') { return $true }
        if ($answer -in 'n', 'no') { return $false }
    }
}

# Shows numbered choices; returns the chosen key, or $null for Q / empty input.
function Read-Choice([string]$Question, $Options) {
    Write-Host ''
    Write-Host "   $Question"
    $keys = @($Options.Keys)
    for ($i = 0; $i -lt $keys.Count; $i++) { Write-Host ('     {0}) {1}' -f ($i + 1), $Options[$keys[$i]]) }
    Write-Host '     Q) Back'
    while ($true) {
        $answer = (Read-Host '   Choose').Trim()
        if (-not $answer -or $answer -ieq 'q') { return $null }
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $keys.Count) { return $keys[$n - 1] }
    }
}

function Read-Secret([string]$Prompt) {
    $secure = Read-Host "   $Prompt" -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)).Trim() }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $secure.Dispose() }
}

function Open-Url([string]$Url) {
    if ($NoBrowser) { Write-Info "Open this page: $Url"; return }
    Write-Info "Opening $Url"
    Start-Process $Url
}

# Runs a console program and returns its exit code and combined output, without
# Windows PowerShell 5.1 turning stderr output into terminating errors.
function Invoke-Native([string]$File, [string[]]$Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $File @Arguments 2>&1 | ForEach-Object { "$_" }
        return @{ Code = $LASTEXITCODE; Output = ($output -join "`n") }
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Test-LocalPort([int]$Number) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        return ($client.ConnectAsync('127.0.0.1', $Number).Wait(400) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

# ------------------------------------------------------------------------------ install folder

# Only you (plus SYSTEM and Administrators) may change what's installed. Without this, a custom
# folder such as C:\Detour would let other accounts on this PC swap wireproxy for their own
# program, which would then run as you when you sign in.
function Protect-InstallDir {
    if (Test-Path -LiteralPath $InstallDir) {
        $known = @('detour.json', 'bin', 'exits', 'extension', 'setup', 'start-exits.vbs') + $V1Files
        $other = @(Get-ChildItem -LiteralPath $InstallDir -Force | Where-Object { $known -notcontains $_.Name })
        if ($other.Count) { throw "$InstallDir has other files in it. Choose an empty folder (or a Detour one) for -InstallDir." }
    } else {
        New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $r = Invoke-Native (Join-Path $System32 'icacls.exe') @($InstallDir, '/inheritance:r', '/grant:r', "*$($me):(OI)(CI)F", '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '/Q')
    if ($r.Code -ne 0) { Write-Warn "Couldn't limit who can change $InstallDir`: $($r.Output)" }
}

# ------------------------------------------------------------------------------ install manifest

function Read-Manifest {
    if (Test-Path -LiteralPath $ManifestPath) {
        $data = [IO.File]::ReadAllText($ManifestPath) | ConvertFrom-Json
        return @{ version = $data.version; exits = @($data.exits | Where-Object { $_ }) }
    }
    return @{ version = $DetourVersion; exits = @() }
}

# firstPort is saved too, so the helper (which browsers start without options) uses the same ports.
function Save-Manifest($Manifest) {
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    $data = [ordered]@{ version = $DetourVersion; firstPort = $FirstPort; exits = @($Manifest.exits | Sort-Object { [int]$_.n }) }
    Write-Utf8 $ManifestPath ((ConvertTo-Json -InputObject $data -Depth 5) + "`r`n")
}

function Get-ExitDir([int]$N) { Join-Path $ExitsDir ([string]$N) }
function Get-ExitPort([int]$N) { $FirstPort + $N - 1 }

function Get-FreeExitNumber($Manifest) {
    $used = @($Manifest.exits | ForEach-Object { [int]$_.n })
    for ($n = 1; $n -le $MaxExits; $n++) {
        if ($used -contains $n) { continue }
        if ((Test-LocalPort (Get-ExitPort $n)) -and -not (Get-ExitProcess $n)) {
            Write-Warn "Port $(Get-ExitPort $n) is used by another program, so skipping exit $n."
            continue
        }
        return $n
    }
    return 0
}

# ------------------------------------------------------------------------------ processes

# The long form of a path (C:\Users\JOHNSM~1\x becomes C:\Users\John Smith\x). Windows reports
# running programs by their long paths, and a short 8.3 name mustn't hide which folder
# something is in.
function Get-LongPath([string]$Path) {
    try {
        $shell = New-Object -ComObject Shell.Application
        if (Test-Path -LiteralPath $Path -PathType Container) { $long = $shell.NameSpace($Path).Self.Path }
        else { $long = $shell.NameSpace((Split-Path -Parent $Path)).ParseName((Split-Path -Leaf $Path)).Path }
        if ($long) { return $long }
    } catch { }
    return $Path
}

# True if $Path is inside the folder $Dir, whichever form (short or long) either is given in.
function Test-InFolder([string]$Path, [string]$Dir) {
    foreach ($root in @($Dir, (Get-LongPath $Dir) | Select-Object -Unique)) {
        foreach ($p in @($Path, (Get-LongPath $Path) | Select-Object -Unique)) {
            if ($p.StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    }
    return $false
}

function Get-OurProcesses {
    $prefixes = @($Bin, (Get-LongPath $Bin) | Select-Object -Unique | ForEach-Object { $_.TrimEnd('\') + '\' })
    @(Get-CimInstance Win32_Process -Filter "Name = 'wireproxy.exe' OR Name = 'tor.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $exe = $_.ExecutablePath; $exe -and @($prefixes | Where-Object { $exe.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count })
}

# $Processes: the result of Get-OurProcesses, when checking several exits in a row.
function Get-ExitProcess([int]$N, $Processes) {
    if (-not $PSBoundParameters.ContainsKey('Processes')) { $Processes = Get-OurProcesses }
    $dir = Get-ExitDir $N
    $dirs = @($dir, (Get-LongPath $dir) | Select-Object -Unique | ForEach-Object { $_.TrimEnd('\') + '\' })
    # The launcher starts each exit with its own folder as the working directory and config path.
    @($Processes | Where-Object { $cmd = $_.CommandLine; $cmd -and @($dirs | Where-Object { $cmd.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count })
}

function Stop-Exits([int[]]$Numbers) {
    $procs = if ($Numbers) { @($Numbers | ForEach-Object { Get-ExitProcess $_ }) } else { Get-OurProcesses }
    foreach ($p in $procs) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { }
        try { (Get-Process -Id $p.ProcessId -ErrorAction Stop).WaitForExit(5000) | Out-Null } catch { }
    }
}

function Stop-V1Proxy {
    $old = Join-Path $InstallDir 'wireproxy.exe'
    Get-Process -Name wireproxy -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and ($_.Path -ieq $old) } |
        ForEach-Object { $_ | Stop-Process -Force; $_.WaitForExit(5000) | Out-Null }
}

function ConvertTo-VbsString([string]$Text) { '"' + $Text.Replace('"', '""') + '"' }

# One VBScript that starts the exits hidden: all of them, or just the one whose number it's
# given. Nothing is logged to disk: wireproxy notes every site it looks up, so its output goes
# to an invisible console instead of a file.
function Write-Launcher($Manifest) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("' Starts Detour's exits without opening any windows (give an exit number to start just")
    $lines.Add("' that one). Written by Detour setup; open Detour setup from the Start menu to change it.")
    $lines.Add('Option Explicit')
    $lines.Add('Dim sh, only')
    $lines.Add('Set sh = CreateObject("WScript.Shell")')
    $lines.Add('only = ""')
    $lines.Add('If WScript.Arguments.Count = 1 Then only = WScript.Arguments(0)')
    foreach ($e in @($Manifest.exits | Sort-Object { [int]$_.n })) {
        $dir = Get-ExitDir $e.n
        if ($e.kind -eq 'tor') {
            $command = '"' + $TorExe + '" -f "' + (Join-Path $dir 'torrc') + '" --defaults-torrc "' + (Join-Path $dir 'torrc-defaults') + '"'
        } else {
            $command = '"' + $WireproxyExe + '" -s -c "' + (Join-Path $dir 'wireproxy.conf') + '"'
        }
        $lines.Add('If only = "" Or only = "' + [int]$e.n + '" Then')
        $lines.Add('    sh.CurrentDirectory = ' + (ConvertTo-VbsString $dir))
        $lines.Add('    sh.Run ' + (ConvertTo-VbsString $command) + ', 0, False')
        $lines.Add('End If')
    }
    Write-Utf8 $Launcher (($lines -join "`r`n") + "`r`n")
}

function New-Shortcut([string]$Path, [string]$Target, [string]$Arguments, [string]$Description, [string]$WorkingDirectory, [string]$Icon) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $Target
    $link.Arguments = $Arguments
    $link.Description = $Description
    if ($WorkingDirectory) { $link.WorkingDirectory = $WorkingDirectory }
    if ($Icon -and (Test-Path -LiteralPath $Icon)) { $link.IconLocation = $Icon }
    $link.Save()
}

# True if a shortcut exists and points into this install folder (so a test copy in another
# folder never touches the real one).
function Test-OurLink([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($Path)
    $prefix = $InstallDir.TrimEnd('\') + '\'
    return ("$($link.Arguments) $($link.WorkingDirectory)\").IndexOf($prefix, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Remove-OurLink([string]$Path) {
    if (Test-OurLink $Path) { Remove-Item -LiteralPath $Path -Force }
}

function Set-Autostart($Manifest) {
    if ($NoAutostart) { return }
    if (-not @($Manifest.exits).Count) { Remove-OurLink $StartupLink; return }
    New-Shortcut $StartupLink (Join-Path $System32 'wscript.exe') ('"' + $Launcher + '"') 'Starts the exits used by the Detour browser extension' $InstallDir
}

# Starts every exit, or with -Only, (re)starts just those and leaves the others running.
function Start-Exits($Manifest, [int[]]$Only) {
    if (-not @($Manifest.exits).Count) { return }
    Write-Launcher $Manifest
    $wscript = Join-Path $System32 'wscript.exe'
    if ($Only) {
        Stop-Exits $Only
        foreach ($n in $Only) { Start-Process -FilePath $wscript -ArgumentList ('"' + $Launcher + '"'), ([string][int]$n) -WorkingDirectory $InstallDir }
    } else {
        Stop-Exits
        Start-Process -FilePath $wscript -ArgumentList ('"' + $Launcher + '"') -WorkingDirectory $InstallDir
    }
    $deadline = (Get-Date).AddSeconds(10)
    $wanted = @($Manifest.exits | Where-Object { -not $Only -or ($Only -contains [int]$_.n) })
    foreach ($e in $wanted) {
        $port = Get-ExitPort $e.n
        while (-not (Test-LocalPort $port) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
        if (-not (Test-LocalPort $port)) {
            Write-Warn "Exit $($e.n) didn't start."
            $log = Join-Path (Get-ExitDir $e.n) 'tor.log'
            if ($e.kind -eq 'tor' -and (Test-Path -LiteralPath $log)) {
                Get-Content -LiteralPath $log -Tail 3 | ForEach-Object { Write-Warn "  $_" }
            } elseif ($e.kind -ne 'tor') {
                $check = Invoke-Native $WireproxyExe @('-n', '-c', (Join-Path (Get-ExitDir $e.n) 'wireproxy.conf'))
                if ($check.Code -ne 0) { Write-Warn "  $($check.Output)" }
            }
        }
    }
}

# ------------------------------------------------------------------------------ pinned downloads

function Test-FileHash([string]$Path, [string]$Sha256) {
    (Test-Path -LiteralPath $Path) -and ((Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash -eq $Sha256)
}

function Save-PinnedArchive($Pin, [string]$Url, [string]$Name) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('detour-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $archive = Join-Path $tmp $Pin.File
    Write-Step "Downloading $Name"
    Invoke-WebRequest -UseBasicParsing -Uri ($Url -f $Pin.File) -OutFile $archive
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash
    if ($actual -ne $Pin.Sha256) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        throw "The download of $($Pin.File) doesn't match the checksum Detour expects, so it was not installed. (Expected $($Pin.Sha256), got $actual.)"
    }
    Write-Ok 'Checksum matches the pinned release'
    return @{ Dir = $tmp; Archive = $archive }
}

function Expand-Pinned($Download, [string[]]$Members) {
    # Windows' own tar (bsdtar), which refuses paths that climb out of the target folder.
    $out = Join-Path $Download.Dir 'x'
    New-Item -ItemType Directory -Path $out | Out-Null
    $result = Invoke-Native (Join-Path $System32 'tar.exe') (@('-xzf', $Download.Archive, '-C', $out) + $Members)
    if ($result.Code -ne 0) { throw "Couldn't unpack $(Split-Path -Leaf $Download.Archive)`n$($result.Output)" }
    return $out
}

function Install-Wireproxy {
    $pin = $Wireproxy[$Arch]
    if (Test-FileHash $WireproxyExe $pin.ExeSha256) { return }
    $old = Join-Path $InstallDir 'wireproxy.exe'
    New-Item -ItemType Directory -Force -Path $Bin | Out-Null
    if (Test-FileHash $old $pin.ExeSha256) {
        # Detour 1.0 already downloaded this exact build.
        Copy-Item -LiteralPath $old -Destination $WireproxyExe -Force
        return
    }
    $download = Save-PinnedArchive $pin $Wireproxy.Url "wireproxy $($Wireproxy.Version) from github.com/windtf/wireproxy"
    try {
        $out = Expand-Pinned $download @('wireproxy.exe')
        $exe = Join-Path $out 'wireproxy.exe'
        if (-not (Test-FileHash $exe $pin.ExeSha256)) { throw "wireproxy.exe in the download isn't the expected build." }
        Copy-Item -LiteralPath $exe -Destination $WireproxyExe -Force
        Write-Ok "Installed wireproxy $($Wireproxy.Version)"
    } finally {
        Remove-Item -LiteralPath $download.Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Install-Tor {
    $pin = $Tor[$Arch]
    $geo = (Join-Path $TorDir 'geoip'), (Join-Path $TorDir 'geoip6')
    if ((Test-FileHash $TorExe $pin.ExeSha256) -and (Test-Path -LiteralPath $geo[0]) -and (Test-Path -LiteralPath $geo[1])) { return }
    $download = Save-PinnedArchive $pin $Tor.Url "Tor $($Tor.Version) from torproject.org"
    try {
        $out = Expand-Pinned $download @('tor/tor.exe', 'data/geoip', 'data/geoip6')
        if (-not (Test-FileHash (Join-Path $out 'tor\tor.exe') $pin.ExeSha256)) { throw "tor.exe in the download isn't the expected build." }
        New-Item -ItemType Directory -Force -Path $TorDir | Out-Null
        Copy-Item -LiteralPath (Join-Path $out 'tor\tor.exe') -Destination $TorExe -Force
        Copy-Item -LiteralPath (Join-Path $out 'data\geoip') -Destination $geo[0] -Force
        Copy-Item -LiteralPath (Join-Path $out 'data\geoip6') -Destination $geo[1] -Force
        Write-Ok "Installed Tor $($Tor.Version)"
    } finally {
        Remove-Item -LiteralPath $download.Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ------------------------------------------------------------------------------ WireGuard files

function Test-IpAddress([string]$Text) {
    $ip = $null
    return [Net.IPAddress]::TryParse($Text, [ref]$ip)
}

function Test-Cidr([string]$Text) {
    if ($Text -notmatch '^([0-9a-fA-F:.]+)/(\d{1,3})$') { return $false }
    return (Test-IpAddress $Matches[1]) -and ([int]$Matches[2] -le 128)
}

function Split-List([string]$Value) {
    @($Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# Reads a WireGuard config and writes a clean copy that keeps only what wireproxy needs.
# Script hooks (PostUp and friends) and anything unexpected are dropped. A config without a DNS
# server gets one, because wireproxy would otherwise look sites up with your normal DNS,
# outside the VPN.
function ConvertFrom-WireGuardText([string]$Text, [string]$SourceName) {
    if (-not $Text) { throw "$SourceName is empty." }
    $iface = [ordered]@{}
    $peers = New-Object System.Collections.Generic.List[object]
    $section = $null
    $dropped = New-Object System.Collections.Generic.List[string]
    foreach ($raw in ($Text -split "`r?`n")) {
        $line = ($raw -replace '\s+#.*$', '').Trim()
        if (-not $line -or $line.StartsWith('#') -or $line.StartsWith(';')) { continue }
        if ($line -match '^\[(\w+)\]$') {
            $section = $Matches[1].ToLowerInvariant()
            if ($section -eq 'peer') { $peers.Add([ordered]@{}) }
            continue
        }
        if ($line -notmatch '^([A-Za-z]+)\s*=\s*(.*)$') { throw "$SourceName has a line Detour doesn't understand: $line" }
        $key = $Matches[1].ToLowerInvariant()
        $value = $Matches[2].Trim()
        if ($section -eq 'interface') {
            if ($key -in 'privatekey', 'address', 'dns', 'mtu') { $iface[$key] = $value } else { $dropped.Add($Matches[1]) }
        } elseif ($section -eq 'peer') {
            if ($key -in 'publickey', 'presharedkey', 'endpoint', 'allowedips', 'persistentkeepalive') { $peers[$peers.Count - 1][$key] = $value } else { $dropped.Add($Matches[1]) }
        }
    }
    if ($peers.Count -ne 1) { throw "$SourceName should describe exactly one VPN server, but it has $($peers.Count)." }
    $peer = $peers[0]
    if ($iface['privatekey'] -notmatch $KeyPattern) { throw "$SourceName has no valid PrivateKey. If your VPN shows the key separately, paste it into the file first." }
    if ($peer['publickey'] -notmatch $KeyPattern) { throw "$SourceName has no valid server PublicKey." }
    if ($peer['presharedkey'] -and $peer['presharedkey'] -notmatch $KeyPattern) { throw "$SourceName has an invalid PresharedKey." }
    if (-not ($peer['endpoint'] -match '^(?:\[[0-9a-fA-F:.]+\]|[A-Za-z0-9.-]+):(\d{1,5})$') -or [int]$Matches[1] -gt 65535) { throw "$SourceName has no valid Endpoint (server address and port)." }
    $addresses = Split-List $iface['address']
    if (-not $addresses -or @($addresses | Where-Object { -not (Test-Cidr $_) }).Count) { throw "$SourceName has no valid Address." }
    $allowed = Split-List $peer['allowedips']
    if (@($allowed | Where-Object { -not (Test-Cidr $_) }).Count) { throw "$SourceName has an invalid AllowedIPs line." }
    if (-not $allowed) { $allowed = @('0.0.0.0/0', '::/0') }
    $dns = @(Split-List $iface['dns'] | Where-Object { Test-IpAddress $_ })
    $addedDns = $false
    if (-not $dns) { $dns = @('1.1.1.1'); $addedDns = $true }

    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('[Interface]')
    $out.Add("PrivateKey = $($iface['privatekey'])")
    $out.Add("Address = $($addresses -join ', ')")
    $out.Add("DNS = $($dns -join ', ')")
    if ($iface['mtu'] -match '^\d{3,4}$' -and [int]$iface['mtu'] -ge 576) { $out.Add("MTU = $($iface['mtu'])") }
    $out.Add('')
    $out.Add('[Peer]')
    $out.Add("PublicKey = $($peer['publickey'])")
    if ($peer['presharedkey']) { $out.Add("PresharedKey = $($peer['presharedkey'])") }
    $out.Add("AllowedIPs = $($allowed -join ', ')")
    $out.Add("Endpoint = $($peer['endpoint'])")
    if ($peer['persistentkeepalive'] -match '^\d{1,5}$') { $out.Add("PersistentKeepalive = $($peer['persistentkeepalive'])") }

    return @{
        Text       = ($out -join "`r`n") + "`r`n"
        Identity   = "$($iface['privatekey'])|$($peer['endpoint'])"
        Endpoint   = $peer['endpoint']
        AddedDns   = $addedDns
        Hooks      = @($dropped | Where-Object { $_ -match '^(Pre|Post)(Up|Down)$' }).Count -gt 0
    }
}

# Returns @{ Name; Text; Source } for a .conf file, or for each .conf inside a .zip file.
function Read-ConfigCandidates([IO.FileInfo]$File, [int]$Room) {
    if ($File.Extension -ieq '.conf') {
        if ($File.Length -gt 64KB) { Write-Warn "$($File.Name) is too big to be a WireGuard file."; return @() }
        return @(@{ Name = $File.BaseName; Text = [IO.File]::ReadAllText($File.FullName); Source = $File.FullName })
    }
    if ($File.Extension -ieq '.zip') {
        if ($File.Length -gt 20MB) { Write-Warn "$($File.Name) is too big."; return @() }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($File.FullName)
        try {
            $entries = @($zip.Entries | Where-Object { $_.Name -like '*.conf' -and $_.Length -lt 64KB })
            if ($entries.Count -gt $Room) {
                Write-Warn "$($File.Name) has $($entries.Count) configs. Download the servers you want one at a time instead."
                return @()
            }
            return @($entries | ForEach-Object {
                $reader = New-Object IO.StreamReader($_.Open())
                try { @{ Name = [IO.Path]::GetFileNameWithoutExtension($_.Name); Text = $reader.ReadToEnd(); Source = $File.FullName } }
                finally { $reader.Dispose() }
            })
        } finally {
            $zip.Dispose()
        }
    }
    return @()
}

function Select-ConfigFiles {
    Add-Type -AssemblyName System.Windows.Forms
    $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Choose WireGuard .conf files from your VPN'
    $dialog.Filter = 'WireGuard configs (*.conf;*.zip)|*.conf;*.zip|All files (*.*)|*.*'
    $dialog.Multiselect = $true
    $dialog.InitialDirectory = Get-DownloadsFolder
    try {
        if ($dialog.ShowDialog($owner) -ne [System.Windows.Forms.DialogResult]::OK) { return @() }
        return @($dialog.FileNames | ForEach-Object { Get-Item -LiteralPath $_ })
    } finally {
        $owner.Dispose()
    }
}

function Get-DownloadsFolder {
    if ($DownloadsDir) { return $DownloadsDir }
    try {
        $path = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        if ($path -and (Test-Path -LiteralPath $path)) { return $path }
    } catch { }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

# Returns 'Enter' or 'F' if one was pressed, otherwise $null, without waiting.
function Read-KeyIfAny {
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Enter') { return 'Enter' }
            if ($key.Key -eq 'F') { return 'F' }
        }
    } catch { }
    return $null
}

# Watches the Downloads folder for WireGuard files saved after it started, until you press
# Enter (or F to pick files yourself instead).
function Wait-ForConfigFiles([int]$Room) {
    $folder = Get-DownloadsFolder
    $since = (Get-Date).AddSeconds(-10)
    $sizes = @{}
    $done = @{}
    $files = New-Object System.Collections.Generic.List[object]
    Write-Host ''
    Write-Info "Watching $folder for the file. Download as many servers as you like"
    Write-Info "(up to $Room) to get fallbacks. Press Enter when you're done, or F to choose files yourself."
    while ($true) {
        $key = Read-KeyIfAny
        if ($key -eq 'Enter') { return $files }
        if ($key -eq 'F') { foreach ($f in Select-ConfigFiles) { $files.Add($f) }; return $files }
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue)) {
            if ($done.ContainsKey($file.FullName) -or $file.LastWriteTime -lt $since -or $file.Extension -notin '.conf', '.zip') { continue }
            # Wait until the browser has finished writing it.
            if ($sizes[$file.FullName] -ne $file.Length) { $sizes[$file.FullName] = $file.Length; continue }
            $done[$file.FullName] = $true
            Write-Ok "Found $($file.Name)"
            $files.Add($file)
            if ($files.Count -ge $Room) { return $files }
        }
        Start-Sleep -Milliseconds 700
    }
}

# $Country is where the exit is meant to come out (US, JP...), if known; the extension's checks
# find out where it really does.
function Add-WireGuardExit($Manifest, $Candidate, [string]$Provider, [string]$Country) {
    $parsed = ConvertFrom-WireGuardText $Candidate.Text $Candidate.Name
    foreach ($e in @($Manifest.exits | Where-Object { $_.kind -eq 'wireguard' })) {
        $existing = Join-Path (Get-ExitDir $e.n) 'wireguard.conf'
        if ((Test-Path -LiteralPath $existing) -and ((ConvertFrom-WireGuardText ([IO.File]::ReadAllText($existing)) 'existing').Identity -eq $parsed.Identity)) {
            Write-Warn "$($Candidate.Name) is already exit $($e.n)."
            return $null
        }
    }
    $n = Get-FreeExitNumber $Manifest
    if (-not $n) { Write-Warn "Detour can use up to $MaxExits exits. Remove one first."; return $null }
    $dir = Get-ExitDir $n
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Write-Utf8 (Join-Path $dir 'wireguard.conf') $parsed.Text
    $label = "$($Providers[$Provider].Short) $($Candidate.Name)".Trim()
    $proxyConfig = @(
        "# Written by Detour setup: exit $n ($label).",
        'WGConfig = wireguard.conf',
        '',
        '[Socks5]',
        "BindAddress = 127.0.0.1:$(Get-ExitPort $n)"
    ) -join "`r`n"
    Write-Utf8 (Join-Path $dir 'wireproxy.conf') ($proxyConfig + "`r`n")
    Install-Wireproxy
    $check = Invoke-Native $WireproxyExe @('-n', '-c', (Join-Path $dir 'wireproxy.conf'))
    if ($check.Code -ne 0) {
        Remove-Item -LiteralPath $dir -Recurse -Force
        throw "wireproxy rejected $($Candidate.Name):`n$($check.Output)"
    }
    $Manifest.exits = @($Manifest.exits) + [pscustomobject]@{ n = $n; port = (Get-ExitPort $n); kind = 'wireguard'; provider = $Provider; label = $label; country = $(if ($Country -cmatch '^[A-Z]{2}$') { $Country } else { '' }) }
    Write-Ok "Added $($Candidate.Name) as exit $n (port $(Get-ExitPort $n))"
    if ($parsed.AddedDns) { Write-Info '(It had no DNS server, so Detour set one that is reached through the VPN.)' }
    if ($parsed.Hooks) { Write-Info '(Its PreUp/PostUp script lines were left out; Detour never runs them.)' }
    return $n
}

function Add-ExitsFromFiles($Manifest, $Files, [string]$Provider, [string]$Country) {
    $added = New-Object System.Collections.Generic.List[int]
    $sources = New-Object System.Collections.Generic.List[string]
    foreach ($file in $Files) {
        $room = $MaxExits - @($Manifest.exits).Count
        foreach ($candidate in (Read-ConfigCandidates $file $room)) {
            try {
                $n = Add-WireGuardExit $Manifest $candidate $Provider $Country
                if ($n) { $added.Add($n); if (-not $sources.Contains($candidate.Source)) { $sources.Add($candidate.Source) } }
            } catch {
                Write-Warn $_.Exception.Message
            }
        }
    }
    return @{ Added = $added; Sources = $sources }
}

# The downloaded originals hold your private key; Detour keeps its own copy.
function Remove-Originals($Sources) {
    $paths = @($Sources | Where-Object { Test-Path -LiteralPath $_ })
    if (-not $paths -or -not (Test-Interactive)) { return }
    Write-Host ''
    Write-Info 'The downloaded file(s) contain your private VPN key. Detour has its own copy now:'
    foreach ($p in $paths) { Write-Info "  $p" }
    if (Read-YesNo 'Delete the downloaded copies?' $true) {
        foreach ($p in $paths) { Remove-Item -LiteralPath $p -Force }
        Write-Ok 'Deleted'
    }
}

# ------------------------------------------------------------------------------ providers

function Add-DownloadedExits($Manifest, [string]$Provider) {
    $p = $Providers[$Provider]
    $room = $MaxExits - @($Manifest.exits).Count
    Write-Title "Add $($p.Short) servers"
    foreach ($s in $p.Steps) { Write-Info $s }
    if ($p.Url) { Open-Url $p.Url }
    if (-not (Test-Interactive)) { Write-Warn 'Run this in a console window to pick up downloads.'; return @{ Added = @(); Sources = @() } }
    $files = @(Wait-ForConfigFiles $room)
    if (-not $files.Count) { Write-Warn 'No files picked up.'; return @{ Added = @(); Sources = @() } }
    return Add-ExitsFromFiles $Manifest $files $Provider
}

function Invoke-NordApi([string]$Path, [hashtable]$Headers) {
    if ($NordApi -notmatch '^https://' -and $NordApi -notmatch '^http://127\.0\.0\.1:\d+$') { throw 'NordApi must be an https:// address.' }
    $params = @{ UseBasicParsing = $true; Uri = "$NordApi$Path"; TimeoutSec = 30 }
    if ($Headers) { $params.Headers = $Headers }
    # Windows PowerShell hands back a JSON array as one object; returning the variable unrolls it.
    $response = Invoke-RestMethod @params
    return $response
}

# NordVPN has no WireGuard downloads, but its API hands out your WireGuard (NordLynx) key in
# exchange for an access token from your Nord Account. The token is used once and not saved.
function Get-NordKey([string]$Token) {
    try {
        $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("token:$Token"))
        $cred = Invoke-NordApi '/v1/users/services/credentials' @{ Authorization = $auth }
    } catch {
        $code = $null
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        if ($code -in 401, 403) { throw 'NordVPN did not accept that token. Generate a new one and try again.' }
        throw "Couldn't reach NordVPN: $($_.Exception.Message)"
    } finally {
        $Token = $null
        $auth = $null
    }
    $key = ([string]$cred.nordlynx_private_key) -replace '\\/', '/'
    if ($key -notmatch $KeyPattern) { throw "NordVPN's reply didn't include a WireGuard key." }
    return $key
}

function Get-NordCountries {
    @(Invoke-NordApi '/v1/servers/countries' | Where-Object { $_.code -match '^[A-Za-z]{2}$' -and $_.id -match '^\d+$' })
}

# Makes up to $Count exits from NordVPN's recommended servers in $Country (one of Get-NordCountries).
function Add-NordServers($Manifest, [string]$Key, $Country, [int]$Count) {
    $query = 'filters%5Bservers_technologies%5D%5Bidentifier%5D=wireguard_udp&filters%5Bcountry_id%5D=' + [int]$Country.id + '&limit=' + $Count
    $servers = @(Invoke-NordApi "/v1/servers/recommendations?$query")
    $result = @{ Added = (New-Object System.Collections.Generic.List[int]); Sources = @() }
    foreach ($s in $servers) {
        $tech = @($s.technologies | Where-Object { $_.identifier -eq 'wireguard_udp' }) | Select-Object -First 1
        $pub = @($tech.metadata | Where-Object { $_.name -eq 'public_key' }) | Select-Object -First 1
        if (-not $pub -or $pub.value -notmatch $KeyPattern -or -not (Test-IpAddress $s.station) -or $s.hostname -notmatch '^[a-z0-9.-]+$') { continue }
        $text = @(
            '[Interface]', "PrivateKey = $Key", 'Address = 10.5.0.2/32', 'DNS = 103.86.96.100', '',
            '[Peer]', "PublicKey = $($pub.value)", 'AllowedIPs = 0.0.0.0/0', "Endpoint = $($s.station):51820", 'PersistentKeepalive = 25'
        ) -join "`r`n"
        try {
            $n = Add-WireGuardExit $Manifest @{ Name = $s.hostname; Text = $text } 'nordvpn' ([string]$Country.code).ToUpperInvariant()
            if ($n) { $result.Added.Add($n) }
        } catch {
            Write-Warn $_.Exception.Message
        }
    }
    if (-not $servers.Count) { Write-Warn "NordVPN didn't suggest any WireGuard servers in $($Country.name)." }
    if ($result.Added.Count) { Write-Info 'All NordVPN exits use the same account key; add Tor as well for a fallback that does not depend on it.' }
    return $result
}

# Without prompts (for the extension): $CountryCode is a two-letter code such as US.
function Add-NordExitsWith($Manifest, [string]$Token, [string]$CountryCode, [int]$Count) {
    $room = $MaxExits - @($Manifest.exits).Count
    if ($room -lt 1) { throw "Detour can use up to $MaxExits exits. Remove one first." }
    $country = @(Get-NordCountries | Where-Object { $_.code -ieq $CountryCode }) | Select-Object -First 1
    if (-not $country) { throw "NordVPN has no servers in $CountryCode." }
    $key = Get-NordKey $Token
    $Token = $null
    try { return Add-NordServers $Manifest $key $country ([Math]::Max(1, [Math]::Min($Count, $room))) }
    finally { $key = $null }
}

function Add-NordExits($Manifest) {
    $room = $MaxExits - @($Manifest.exits).Count
    Write-Title 'Add NordVPN servers'
    Write-Info 'NordVPN does not offer WireGuard files, so Detour makes them with an access token:'
    Write-Info 'In your Nord Account, generate a new access token (any expiry) and copy it.'
    Open-Url 'https://my.nordaccount.com/dashboard/nordvpn/access-tokens/'
    if (-not (Test-Interactive)) { Write-Warn 'Run this in a console window to paste the token.'; return @{ Added = @(); Sources = @() } }
    $token = Read-Secret 'Paste the access token here (it will not be shown or saved)'
    if (-not $token) { return @{ Added = @(); Sources = @() } }
    $key = Get-NordKey $token
    $token = $null

    $countries = @(Get-NordCountries)
    $default = 'US'
    $country = $null
    while (-not $country) {
        $answer = (Read-Host "   Which country? Type a name or code [$default]").Trim()
        if (-not $answer) { $answer = $default }
        $country = $countries | Where-Object { $_.code -ieq $answer -or $_.name -ieq $answer } | Select-Object -First 1
        if (-not $country) { $country = @($countries | Where-Object { $_.name -like "$answer*" }) | Select-Object -First 1 }
        if (-not $country) { Write-Warn "NordVPN has no servers in '$answer'." }
    }
    $count = [Math]::Min(2, $room)
    if ($room -gt 1) {
        $answer = (Read-Host "   How many servers in $($country.name)? Extra ones are fallbacks (1-$room) [$count]").Trim()
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $room) { $count = $n }
    }
    try { return Add-NordServers $Manifest $key $country $count }
    finally { $key = $null }
}

function Get-DirectTrace {
    if (-not (Test-Path -LiteralPath $Curl)) { return $null }
    $r = Invoke-Native $Curl @('-s', '--max-time', '8', $TraceUrl)
    $trace = @{}
    if ($r.Output -match '(?m)^ip=(\S+)') { $trace.ip = $Matches[1] }
    if ($r.Output -match '(?m)^loc=([A-Z0-9]{2})') { $trace.loc = $Matches[1] }
    if ($trace.loc) { return $trace }
    return $null
}

# Tor is free and needs no account. With a $Country (US, JP...), Detour's Tor exit only uses exit
# relays there. Without one, it never uses exit relays in your own country (or ones whose
# country is unknown), so sites see you somewhere else.
function Add-TorExit($Manifest, [string]$Country) {
    Write-Title 'Add a Tor exit'
    $Country = if ($Country -cmatch '^[A-Z]{2}$') { $Country } else { '' }
    if (@($Manifest.exits | Where-Object { $_.kind -eq 'tor' -and [string]$_.country -eq $Country }).Count) {
        $where = if ($Country) { " for $Country" } else { '' }
        Write-Warn "You already have a Tor exit$where."
        return @{ Added = @(); Sources = @() }
    }
    Write-Info 'Tor is free and needs no account. It is slower than a VPN, and some sites block it.'
    Write-Info 'It sends traffic through three volunteer-run relays, so no single one sees both you and the site.'
    $n = Get-FreeExitNumber $Manifest
    if (-not $n) { Write-Warn "Detour can use up to $MaxExits exits. Remove one first."; return @{ Added = @(); Sources = @() } }
    Install-Tor
    if ($Country) {
        $nodes = "ExitNodes {$($Country.ToLowerInvariant())}`r`nStrictNodes 1"
        $label = "Tor ($Country)"
    } else {
        $direct = Get-DirectTrace
        $exclude = @('{??}')
        $label = 'Tor'
        if ($direct -and $direct.loc -match '^[A-Z]{2}$') {
            $exclude = @('{' + $direct.loc.ToLowerInvariant() + '}') + $exclude
            $label = "Tor (no exits in $($direct.loc))"
        } else {
            Write-Warn "Couldn't tell which country you're in, so Tor may sometimes exit there. Add the Tor exit again later to fix that."
        }
        $nodes = "ExcludeExitNodes $($exclude -join ',')"
    }
    $dir = Get-ExitDir $n
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'data') | Out-Null
    # Paths are relative to the exit's folder (Tor runs there), which avoids quoting trouble with
    # spaces or # in the Windows user name. Tor notes in its log that they're relative; that's fine.
    $torrc = @(
        "# Written by Detour setup: exit $n ($label).",
        "SocksPort 127.0.0.1:$(Get-ExitPort $n)",
        'ClientOnly 1',
        $nodes,
        'DataDirectory data',
        'GeoIPFile ..\..\bin\tor\geoip',
        'GeoIPv6File ..\..\bin\tor\geoip6',
        'AvoidDiskWrites 1',
        # Notice-level messages never include the sites you visit (Tor scrubs them).
        'Log notice file tor.log'
    ) -join "`r`n"
    Write-Utf8 (Join-Path $dir 'torrc') ($torrc + "`r`n")
    Write-Utf8 (Join-Path $dir 'torrc-defaults') ''
    Push-Location -LiteralPath $dir
    try {
        $check = Invoke-Native $TorExe @('--verify-config', '-f', 'torrc', '--defaults-torrc', 'torrc-defaults')
    } finally {
        Pop-Location
    }
    if ($check.Code -ne 0) {
        Remove-Item -LiteralPath $dir -Recurse -Force
        throw "Tor rejected its config:`n$($check.Output)"
    }
    $Manifest.exits = @($Manifest.exits) + [pscustomobject]@{ n = $n; port = (Get-ExitPort $n); kind = 'tor'; provider = 'tor'; label = $label; country = $Country }
    Write-Ok "Added Tor as exit $n (port $(Get-ExitPort $n))"
    return @{ Added = @($n); Sources = @() }
}

# ------------------------------------------------------------------------------ checking exits

function Get-CurlProblem([int]$Code) {
    switch ($Code) {
        7 { return 'not running' }
        97 { return "running, but can't get through its VPN (the server may be down, or the file revoked or expired)" }
        28 { return 'timed out' }
        default { return "failed (curl error $Code)" }
    }
}

function Test-Exit($Exit, $Direct, [int]$WaitSeconds = 0) {
    $port = Get-ExitPort $Exit.n
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ($true) {
        $r = Invoke-Native $Curl @('-s', '--max-time', '20', '--socks5-hostname', "127.0.0.1:$port", $TraceUrl)
        if ($r.Output -match '(?m)^loc=([A-Z0-9]{2})') { break }
        if ((Get-Date) -ge $deadline) { return @{ Ok = $false; Text = Get-CurlProblem $r.Code } }
        Start-Sleep -Seconds 3
    }
    $loc = $Matches[1]
    $ip = if ($r.Output -match '(?m)^ip=(\S+)') { $Matches[1] } else { '?' }
    $where = if ($loc -eq 'T1') { 'the Tor network' } else { $loc }
    if ($Direct -and $Direct.ip -eq $ip) { return @{ Ok = $false; Text = "connects, but sites still see your own IP ($ip)" } }
    if ($Direct -and $Direct.loc -eq $loc) { return @{ Ok = $false; Text = "exits in $loc, the same country as you, so blocks there still apply" } }
    $text = "working: sites see $where ($ip)"
    # Imgur blocks the UK, which is what Detour was first made for.
    if ($Direct -and $Direct.loc -eq 'GB') {
        $imgur = Invoke-Native $Curl @('-s', '--http1.1', '-o', 'NUL', '-D', '-', '--max-time', '20', '--socks5-hostname', "127.0.0.1:$port", 'https://i.imgur.com/removed.png')
        if ($imgur.Output -match 'not (available|viewable) in your') { $text += ', but Imgur still says it is blocked' }
        elseif ($imgur.Output -match '^HTTP/\S+ 200') { $text += ', Imgur loads' }
    }
    return @{ Ok = $true; Text = $text }
}

function Show-Exits($Manifest, [switch]$Check, [int[]]$New) {
    $exits = @($Manifest.exits | Sort-Object { [int]$_.n })
    if (-not $exits.Count) { Write-Info 'No exits yet.'; return 0 }
    $direct = $null
    if ($Check) {
        $direct = Get-DirectTrace
        if ($direct) { Write-Info "Without Detour, sites see you in $($direct.loc) ($($direct.ip))." }
    }
    $working = 0
    foreach ($e in $exits) {
        $line = 'Exit {0}  port {1}  {2}' -f $e.n, (Get-ExitPort $e.n), $e.label
        if (-not $Check) { Write-Info $line; continue }
        # Tor needs up to a minute to connect after it starts.
        $wait = if ($e.kind -eq 'tor' -and $New -contains [int]$e.n) { 90 } elseif ($e.kind -eq 'tor') { 30 } else { 0 }
        if ($wait -ge 90) { Write-Info "Exit $($e.n): waiting for Tor to connect (this can take a minute)..." }
        $result = Test-Exit $e $direct $wait
        if ($result.Ok) { $working++; Write-Ok "$line - $($result.Text)" } else { Write-Warn "$line - $($result.Text)" }
    }
    return $working
}

# ------------------------------------------------------------------------------ removing

function Remove-ExitNumber($Manifest, [int]$N) {
    $exit = @($Manifest.exits | Where-Object { [int]$_.n -eq $N }) | Select-Object -First 1
    if (-not $exit) { Write-Warn "There is no exit $N."; return }
    Stop-Exits @($N)
    $dir = Get-ExitDir $N
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    $Manifest.exits = @($Manifest.exits | Where-Object { [int]$_.n -ne $N })
    if ($exit.kind -eq 'tor' -and -not @($Manifest.exits | Where-Object { $_.kind -eq 'tor' }).Count -and (Test-Path -LiteralPath $TorDir)) {
        Remove-Item -LiteralPath $TorDir -Recurse -Force
    }
    Save-Manifest $Manifest
    Write-Launcher $Manifest
    Set-Autostart $Manifest
    Write-Ok "Removed exit $N ($($exit.label))"
}

function Remove-Everything {
    Write-Step 'Removing Detour'
    Set-Location -LiteralPath ([IO.Path]::GetTempPath())
    Stop-Exits
    Stop-V1Proxy
    foreach ($link in $StartupLink, $V1StartupLink, $StartMenuLink) { Remove-OurLink $link }
    if (Test-OurUninstallKey) { Remove-Item -Path $UninstallKey -Recurse -Force }
    Unregister-Helper
    foreach ($dir in $Bin, $ExitsDir) {
        if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    if (Test-OurExtension $ExtensionDir) { Remove-Item -LiteralPath $ExtensionDir -Recurse -Force }
    if (Test-Path -LiteralPath (Join-Path $SetupDir 'detour-setup.ps1')) { Remove-Item -LiteralPath $SetupDir -Recurse -Force }
    foreach ($file in @($Launcher, $ManifestPath) + @($V1Files | ForEach-Object { Join-Path $InstallDir $_ })) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
    if ((Test-Path -LiteralPath $InstallDir) -and -not (Get-ChildItem -LiteralPath $InstallDir -Force)) {
        Remove-Item -LiteralPath $InstallDir -Force
    }
    Write-Ok "Removed the exits, wireproxy, Tor and everything else Detour setup put in $InstallDir"
    Write-Info 'If Detour is still in your browser, remove it on its extensions page too.'
}

# ------------------------------------------------------------------------------ installing

function Test-OurExtension([string]$Dir) {
    $manifest = Join-Path $Dir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifest)) { return $false }
    try { return ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).name -eq 'Detour' } catch { return $false }
}

function Copy-Folder([string]$From, [string]$To) {
    if (Test-Path -LiteralPath $To) { Remove-Item -LiteralPath $To -Recurse -Force }
    Copy-Item -LiteralPath $From -Destination $To -Recurse -Force
}

# Detour 1.0 kept one proxy (wireproxy.exe, wireguard.conf, ...) directly in the install folder.
function Move-V1Install($Manifest) {
    $oldConfig = Join-Path $InstallDir 'wireguard.conf'
    if (-not (Test-Path -LiteralPath $oldConfig)) { return }
    Write-Step 'Moving your Detour 1.0 proxy over to the new layout'
    Stop-V1Proxy
    Remove-OurLink $V1StartupLink
    try {
        $n = Add-WireGuardExit $Manifest @{ Name = '(from Detour 1.0)'; Text = [IO.File]::ReadAllText($oldConfig) } 'other'
        if ($n) { Save-Manifest $Manifest }
    } catch {
        Write-Warn "Couldn't keep your old WireGuard config: $($_.Exception.Message)"
        Write-Warn 'Add it again with "Add exits".'
        return
    }
    foreach ($file in $V1Files) {
        $path = Join-Path $InstallDir $file
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    # wireproxy.log is gone too: Detour 1.0 let it record the sites it looked up.
    Write-Ok 'Done. (Its old log, which listed sites you visited through it, was deleted.)'
}

function Test-OurUninstallKey {
    try { return (Get-ItemProperty -Path $UninstallKey -ErrorAction Stop).InstallLocation -ieq $InstallDir } catch { return $false }
}

function Register-Uninstaller {
    New-Item -Path $UninstallKey -Force | Out-Null
    $script = Join-Path $SetupDir 'detour-setup.ps1'
    $ps = Join-Path $System32 'WindowsPowerShell\v1.0\powershell.exe'
    $values = @{
        DisplayName     = 'Detour'
        DisplayVersion  = $DetourVersion
        Publisher       = 'Detour'
        InstallLocation = $InstallDir
        DisplayIcon     = Join-Path $SetupDir 'detour.ico'
        UninstallString = '"' + $ps + '" -NoProfile -ExecutionPolicy Bypass -File "' + $script + '" -Uninstall'
        NoModify        = 1
        NoRepair        = 1
    }
    foreach ($name in $values.Keys) {
        $type = if ($values[$name] -is [int]) { 'DWord' } else { 'String' }
        New-ItemProperty -Path $UninstallKey -Name $name -Value $values[$name] -PropertyType $type -Force | Out-Null
    }
    New-Shortcut $StartMenuLink $ps ('-NoProfile -ExecutionPolicy Bypass -File "' + $script + '"') 'Add, test or remove the exits the Detour extension uses' $InstallDir $values.DisplayIcon
}

# The browsers find the helper through a small manifest (written next to it) that says which
# program to start and which extensions may start it.
function Get-HelperManifestPath { Join-Path $SetupDir "$HelperName.json" }

function Test-OurHelperKey([string]$Key) {
    try { $value = (Get-Item -LiteralPath $Key -ErrorAction Stop).GetValue('') } catch { return $false }
    return $value -and ([string]$value).StartsWith($SetupDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Register-Helper {
    $manifest = [ordered]@{
        name            = $HelperName
        description     = "Detour's Windows helper: adds, starts and removes the exits the Detour extension uses."
        path            = Join-Path $SetupDir 'detour-helper.cmd'
        type            = 'stdio'
        allowed_origins = @($ExtensionIds | ForEach-Object { "chrome-extension://$_/" })
    }
    Write-Utf8 (Get-HelperManifestPath) ((ConvertTo-Json -InputObject $manifest -Depth 3) + "`r`n")
    foreach ($root in $HelperKeys) {
        $key = "$root\$HelperName"
        New-Item -Path $key -Force | Out-Null
        Set-Item -LiteralPath $key -Value (Get-HelperManifestPath)
    }
}

# Only removes registrations that point into this install (so a test copy never touches yours).
function Unregister-Helper {
    foreach ($root in $HelperKeys) {
        $key = "$root\$HelperName"
        if (Test-OurHelperKey $key) { Remove-Item -LiteralPath $key -Recurse -Force }
    }
}

$BrowserDefs = @(
    @{ Name = 'Brave'; Page = 'brave://extensions'; Paths = @('BraveSoftware\Brave-Browser\Application\brave.exe'); ProgId = 'Brave' },
    @{ Name = 'Google Chrome'; Page = 'chrome://extensions'; Paths = @('Google\Chrome\Application\chrome.exe'); ProgId = 'ChromeHTML' },
    @{ Name = 'Microsoft Edge'; Page = 'edge://extensions'; Paths = @('Microsoft\Edge\Application\msedge.exe'); ProgId = 'MSEdge' },
    @{ Name = 'Vivaldi'; Page = 'vivaldi://extensions'; Paths = @('Vivaldi\Application\vivaldi.exe'); ProgId = 'Vivaldi' },
    @{ Name = 'Opera'; Page = 'opera://extensions'; Paths = @('Programs\Opera\opera.exe', 'Programs\Opera\launcher.exe'); ProgId = 'OperaStable' },
    @{ Name = 'Opera GX'; Page = 'opera://extensions'; Paths = @('Programs\Opera GX\opera.exe', 'Programs\Opera GX\launcher.exe'); ProgId = 'OperaGX' },
    @{ Name = 'Chromium'; Page = 'chrome://extensions'; Paths = @('Chromium\Application\chrome.exe'); ProgId = 'Chromium' }
)

function Find-Browsers {
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) | Where-Object { $_ }
    $progId = ''
    try { $progId = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -ErrorAction Stop).ProgId } catch { }
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($b in $BrowserDefs) {
        $exe = $null
        foreach ($root in $roots) {
            foreach ($rel in $b.Paths) {
                $candidate = Join-Path $root $rel
                if (-not $exe -and (Test-Path -LiteralPath $candidate)) { $exe = $candidate }
            }
        }
        if ($exe) { $found.Add(@{ Name = $b.Name; Page = $b.Page; Exe = $exe; Default = ($progId -and $progId.StartsWith($b.ProgId)) }) }
    }
    $firefox = @($roots | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'Mozilla Firefox\firefox.exe') }).Count -gt 0
    return @{ List = @($found | Sort-Object { -not $_.Default }); Firefox = $firefox }
}

function ConvertTo-Html([string]$Text) {
    $Text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
}

# Browsers don't let other programs open their extensions page or add an extension from a
# folder (that's how malware hijacks browsers), so this opens a short guide in the browser
# with the two things to copy.
function Show-BrowserSteps {
    Write-Title 'Add Detour to your browser'
    $browsers = Find-Browsers
    if ($browsers.Firefox -and -not $browsers.List.Count) { Write-Warn 'Detour works in Chromium-based browsers (Brave, Chrome, Edge, Vivaldi, Opera). Firefox is not supported yet.' }
    if (-not $browsers.List.Count) {
        Write-Warn "No supported browser found. In a Chromium-based browser, load the folder $ExtensionDir as an unpacked extension."
        return
    }
    $options = [ordered]@{}
    foreach ($b in $browsers.List) { $options[$b.Name] = $b.Name + $(if ($b.Default) { ' (your default browser)' } else { '' }) }
    $choice = if (Test-Interactive) { Read-Choice 'Which browser should Detour go in? (You can run this again for another.)' $options } else { $browsers.List[0].Name }
    if (-not $choice) { return }
    $browser = @($browsers.List | Where-Object { $_.Name -eq $choice })[0]
    $template = Join-Path $PSScriptRoot 'install-guide.html'
    if (-not (Test-Path -LiteralPath $template)) { $template = Join-Path $SetupDir 'install-guide.html' }
    $guide = Join-Path $SetupDir 'browser-steps.html'
    # Ukai-tan waves hello from the page itself (as a data: URL: the page allows no other images).
    $picture = Join-Path (Split-Path -Parent $template) 'ukai-tan.png'
    $ukai = ''
    if (Test-Path -LiteralPath $picture) {
        $ukai = '<img class="ukai" alt="Ukai-tan, Detour''s mascot" src="data:image/png;base64,' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($picture)) + '">'
    }
    $html = [IO.File]::ReadAllText($template).Replace('{{UKAI}}', $ukai).Replace('{{BROWSER}}', (ConvertTo-Html $browser.Name)).Replace('{{PAGE}}', (ConvertTo-Html $browser.Page)).Replace('{{FOLDER}}', (ConvertTo-Html $ExtensionDir))
    New-Item -ItemType Directory -Force -Path $SetupDir | Out-Null
    Write-Utf8 $guide $html
    if (-not $NoBrowser) { try { Set-Clipboard -Value $browser.Page } catch { } }
    Write-Info "1. In $($browser.Name), paste $($browser.Page) into the address bar (it's on your clipboard) and press Enter."
    Write-Info '2. Turn on Developer mode (a switch at the top right, or bottom left in Opera).'
    Write-Info "3. Click Load unpacked and choose this folder: $ExtensionDir"
    if ($browser.Name -eq 'Microsoft Edge') { Write-Info '   (Edge asks about developer-mode extensions when it starts; choose to keep Detour.)' }
    Write-Info "Detour's settings then open and help you add exits."
    if (-not $NoBrowser) {
        Start-Process -FilePath $browser.Exe -ArgumentList ('"' + ([Uri]$guide).AbsoluteUri + '"')
        Write-Info "These steps are also open in $($browser.Name), with buttons to copy each part."
    }
}

function Install-Detour($Manifest) {
    $source = Split-Path -Parent $PSScriptRoot
    if (-not (Test-OurExtension (Join-Path $source 'extension'))) { throw "Run this from the Detour folder you downloaded (the extension folder should be next to setup)." }
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    $same = [IO.Path]::GetFullPath($source).TrimEnd('\') -ieq [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
    Write-Title "Installing Detour $DetourVersion"
    Write-Info "Everything goes in $InstallDir"
    Move-V1Install $Manifest
    if (-not $same) {
        Copy-Folder (Join-Path $source 'extension') $ExtensionDir
        Copy-Folder (Join-Path $source 'setup') $SetupDir
        Write-Ok 'Copied the extension and setup'
    }
    if (-not $NoShortcuts) {
        Register-Uninstaller
        Write-Ok 'Added "Detour setup" to the Start menu and Detour to Settings > Apps'
        Register-Helper
        Write-Ok "Registered Detour's helper with your browsers"
    }
}

# ------------------------------------------------------------------------------ menu

function Complete-Changes($Manifest, $Result) {
    $added = @($Result.Added)
    Save-Manifest $Manifest
    Set-Autostart $Manifest
    if (-not $added.Count) { return }
    Write-Step 'Starting the exits'
    Start-Exits $Manifest $added
    Write-Step 'Checking where sites will see you'
    [void](Show-Exits $Manifest -Check -New $added)
    if (@($Result.Sources).Count) { Remove-Originals $Result.Sources }
    if (-not $NoAutostart) { Write-Ok 'The exits start by themselves when you sign in to Windows.' }
    Write-Info "Detour's settings page picks up new exits when you next open it."
}

function Invoke-AddExit($Manifest) {
    if (@($Manifest.exits).Count -ge $MaxExits) { Write-Warn "You already have $MaxExits exits, the most Detour uses. Remove one first."; return }
    $options = [ordered]@{}
    foreach ($k in $Providers.Keys) { $options[$k] = $Providers[$k].Name }
    $provider = Read-Choice 'Which VPN do you use?' $options
    if (-not $provider) { return }
    try {
        $result = switch ($provider) {
            'nordvpn' { Add-NordExits $Manifest }
            'tor' { Add-TorExit $Manifest }
            default { Add-DownloadedExits $Manifest $provider }
        }
        Complete-Changes $Manifest $result
    } catch {
        Write-Warn $_.Exception.Message
    }
}

function Invoke-Menu($Manifest) {
    while ($true) {
        Write-Title 'Detour setup'
        [void](Show-Exits $Manifest)
        $options = [ordered]@{ add = 'Add exits'; test = 'Test exits'; remove = 'Remove an exit' }
        if (Test-OurExtension $ExtensionDir) { $options['browser'] = 'Add Detour to a browser' }
        $options['uninstall'] = 'Remove Detour from this PC'
        $choice = Read-Choice 'What would you like to do?' $options
        switch ($choice) {
            'add' { Invoke-AddExit $Manifest }
            'test' { Write-Step 'Checking where sites will see you'; [void](Show-Exits $Manifest -Check) }
            'remove' {
                $answer = (Read-Host '   Which exit number?').Trim()
                $n = 0
                if ([int]::TryParse($answer, [ref]$n)) { Remove-ExitNumber $Manifest $n }
            }
            'browser' { Show-BrowserSteps }
            'uninstall' {
                if (Read-YesNo 'Stop all exits and remove Detour from this PC?' $false) { Remove-Everything; return }
            }
            default { return }
        }
    }
}

# First run after installing: show how to add the extension, whose settings page then helps
# add exits (VPN servers or Tor). Exits that already exist keep running.
function Invoke-FirstRun($Manifest) {
    if (@($Manifest.exits).Count) {
        Write-Title 'Your exits'
        [void](Show-Exits $Manifest)
        Save-Manifest $Manifest
        Set-Autostart $Manifest
        Start-Exits $Manifest
    }
    Show-BrowserSteps
    Write-Host ''
    Write-Ok "All done. Add and manage exits in Detour's settings (or with Detour setup in the Start menu)."
}

# ------------------------------------------------------------------------------ main

# Dot-sourcing the script (as the tests do) loads its functions without running anything.
if ($MyInvocation.InvocationName -eq '.') { return }

$exitCode = 0
$interactive = Test-Interactive
try {
    if ($Uninstall) {
        Remove-Everything
    } else {
        Protect-InstallDir
        $manifest = Read-Manifest
        if ($Install) { Install-Detour $manifest } else { Move-V1Install $manifest }
        if ($RemoveExit) {
            Remove-ExitNumber $manifest $RemoveExit
        } elseif ($WireGuardConfig -or $AddTor) {
            $result = @{ Added = (New-Object System.Collections.Generic.List[int]); Sources = (New-Object System.Collections.Generic.List[string]) }
            if ($WireGuardConfig) {
                $files = @($WireGuardConfig | ForEach-Object { Get-Item -LiteralPath $_ })
                $r = Add-ExitsFromFiles $manifest $files 'other'
                foreach ($n in $r.Added) { $result.Added.Add($n) }
                foreach ($s in $r.Sources) { $result.Sources.Add($s) }
            }
            if ($AddTor) {
                $r = Add-TorExit $manifest
                foreach ($n in $r.Added) { $result.Added.Add($n) }
            }
            Complete-Changes $manifest $result
            if ($Install) { Show-BrowserSteps }
        } elseif ($Test) {
            Write-Step 'Checking where sites will see you'
            if (-not (Show-Exits $manifest -Check)) { $script:exitCode = 2 }
        } elseif ($Install -and $interactive) {
            Invoke-FirstRun $manifest
        } elseif ($interactive) {
            Invoke-Menu $manifest
        } else {
            Save-Manifest $manifest
            Set-Autostart $manifest
            if (@($manifest.exits).Count) { Start-Exits $manifest }
            [void](Show-Exits $manifest)
        }
    }
} catch {
    Write-Host ''
    Write-Host "Detour setup stopped: $($_.Exception.Message)" -ForegroundColor Red
    $script:exitCode = 1
}
if ($interactive) {
    Write-Host ''
    [void](Read-Host '   Press Enter to close')
}
exit $(if ($script:exitCode) { $script:exitCode } else { 0 })
