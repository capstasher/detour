# Runs detour-setup.ps1 for real in sandbox folders (other ports, no shortcuts, no autostart):
# downloads the pinned wireproxy and Tor, starts exits, tests, removes, uninstalls, and checks
# that an install made by Detour 1.0 is moved over.
param(
    [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$Scratch = (Join-Path $env:TEMP 'detour-tests')
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Scratch | Out-Null
# A WireGuard file for a server that doesn't exist (a TEST-NET address): the exit starts but can't connect.
$DummyConfig = @'
[Interface]
PrivateKey = td0onzPFO7fkAvAAWy9D5pySyNa9rrAbBhFEiL7I5G8=
Address = 10.2.0.2/32
DNS = 10.2.0.1

[Peer]
PublicKey = oRcXzehVdTka0vN2uhBAQJr2y9cvjzdxgT68Iv/iPGM=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 192.0.2.10:51820
'@
$script = Join-Path $Root 'setup\detour-setup.ps1'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $results.Add(@{ Name = $Name; Ok = $Ok })
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0}  {1}{2}" -f $tag, $Name, $(if ($Detail) { "  [$Detail]" } else { '' }))
}
function Run-Setup([string]$Dir, [int]$Port, [string[]]$More) {
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-InstallDir', $Dir, '-FirstPort', $Port, '-NoAutostart', '-NoShortcuts', '-NoBrowser', '-Yes') + $More
    $out = & powershell.exe @args 2>&1 | ForEach-Object { "$_" }
    return @{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}
function Our-Processes([string]$Dir) {
    @(Get-CimInstance Win32_Process -Filter "Name = 'wireproxy.exe' OR Name = 'tor.exe'" | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($Dir, [StringComparison]::OrdinalIgnoreCase) })
}
function Mask([string]$Text) { $Text -replace '(\d+\.\d+)\.\d+\.\d+', '$1.x.x' }

$startup = [Environment]::GetFolderPath('Startup')
$before = @(Get-ChildItem $startup | ForEach-Object Name) -join '|'
$programsLink = Join-Path ([Environment]::GetFolderPath('Programs')) 'Detour setup.lnk'

# ---------------------------------------------------------------- A: fresh install, two exits
$a = Join-Path $Scratch 'sandbox-a'
if (Test-Path $a) { Remove-Item $a -Recurse -Force }
$dummy = Join-Path $Scratch 'sandbox-input\us-dummy.conf'
New-Item -ItemType Directory -Force -Path (Split-Path $dummy) | Out-Null
Set-Content -Path $dummy -Value $DummyConfig

$r = Run-Setup $a 26344 @('-WireGuardConfig', $dummy)
Write-Host (Mask $r.Out)
$exe = Join-Path $a 'bin\wireproxy.exe'
Check 'wireproxy downloaded and matches the pinned hash' ((Test-Path $exe) -and (Get-FileHash $exe).Hash -eq 'B176B561FD8BF15D828FCAB484CFD5B4FB941CB9F61807901CA64B955AF27E1F')
Check 'exit 1 written (clean WireGuard copy + wireproxy config)' ((Test-Path "$a\exits\1\wireguard.conf") -and ((Get-Content -Raw "$a\exits\1\wireproxy.conf") -match 'BindAddress = 127\.0\.0\.1:26344'))
Check 'original download kept when not asked (non-interactive)' (Test-Path $dummy)
Check 'exit 1 is listening on 127.0.0.1:26344' ((New-Object Net.Sockets.TcpClient).ConnectAsync('127.0.0.1', 26344).Wait(1000))
Check 'dead WireGuard server is reported, not hidden' ($r.Out -match "Exit 1 .* - (running, but can't get through its VPN|timed out)")
Check 'no log file for the wireproxy exit' (-not (Get-ChildItem "$a\exits\1" -Filter *.log))
$acl = Get-Acl $a
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$sids = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique)
Check 'install folder: inheritance off, only you + SYSTEM + Administrators' ($acl.AreAccessRulesProtected -and -not ($sids | Where-Object { $_ -notin @($me, 'S-1-5-18', 'S-1-5-32-544') })) ($sids -join ',')
$keyAcl = Get-Acl "$a\exits\1\wireguard.conf"
Check 'private key file inherits that (no other accounts)' (-not ($keyAcl.Access | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -notin @($me, 'S-1-5-18', 'S-1-5-32-544') }))
$busy = Join-Path $Scratch 'sandbox-busy'
New-Item -ItemType Directory -Force -Path $busy | Out-Null
Set-Content (Join-Path $busy 'my-notes.txt') 'not Detour'
$r2 = Run-Setup $busy 26390 @('-Test')
Check 'refuses to take over a folder with other files in it' ($r2.Code -eq 1 -and $r2.Out -match 'other files' -and (Get-Acl $busy).AreAccessRulesProtected -eq $false) $r2.Out
Remove-Item $busy -Recurse -Force

$r = Run-Setup $a 26344 @('-AddTor')
Write-Host (Mask $r.Out)
$tor = Join-Path $a 'bin\tor\tor.exe'
Check 'Tor downloaded and matches the pinned hash' ((Test-Path $tor) -and (Get-FileHash $tor).Hash -eq 'DA22856F95EE24F8ACE4AD1AB04ACBD818FD6C3042BC3CF8F1D7CC3FA3EDCB2B')
$torrc = Get-Content -Raw "$a\exits\2\torrc"
Check 'Tor exit avoids relays in this country' ($torrc -match 'ExcludeExitNodes \{gb\},\{\?\?\}') ($torrc -split "`n" | Select-String Exclude)
Check 'Tor exit works (sites see the Tor network)' ($r.Out -match 'Exit 2 .* - working: sites see the Tor network')
$procs = @(Our-Processes $a)
Check 'both exits running from the sandbox bin folder' ($procs.Count -eq 2) ($procs | ForEach-Object Name) -join ','

$r = Run-Setup $a 26344 @('-Test')
Check '-Test exits 0 when an exit works' ($r.Code -eq 0) "code $($r.Code)"
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
[string]$imgur = (& $curl -s --http1.1 -o NUL -D - --max-time 30 --socks5-hostname 127.0.0.1:26345 https://i.imgur.com/removed.png | Select-Object -First 1)
Check 'Imgur loads through the Tor exit' ([bool]($imgur -match '^HTTP/1\.1 200 OK')) $imgur
$torLog = Get-Content -Raw "$a\exits\2\tor.log"
Check "Tor's log doesn't name the sites visited" ($torLog -notmatch 'imgur|cloudflare') "$((Get-Item "$a\exits\2\tor.log").Length) bytes"

$r = Run-Setup $a 26344 @('-RemoveExit', '1')
$procs = @(Our-Processes $a)
Check 'removing exit 1 stops it and deletes its folder' ((-not (Test-Path "$a\exits\1")) -and $procs.Count -eq 1 -and $procs[0].Name -eq 'tor.exe') "procs: $(($procs | ForEach-Object Name) -join ','); dir: $(Test-Path "$a\exits\1"); out: $($r.Out)" 
$m = Get-Content -Raw "$a\detour.json" | ConvertFrom-Json
Check 'manifest lists only the Tor exit' (@($m.exits).Count -eq 1 -and $m.exits[0].kind -eq 'tor')
Check 'launcher no longer starts wireproxy' ((Get-Content -Raw "$a\start-exits.vbs") -notmatch 'wireproxy')

$savedExe = Join-Path $Scratch 'wireproxy-from-a.exe'
Copy-Item "$a\bin\wireproxy.exe" $savedExe -Force
$r = Run-Setup $a 26344 @('-Uninstall')
Start-Sleep -Milliseconds 500
Check 'uninstall stops everything and removes the folder' ((-not (Test-Path $a)) -and (Our-Processes $a).Count -eq 0) $r.Out

# ---------------------------------------------------------------- B: upgrade from Detour 1.0
$b = Join-Path $Scratch 'sandbox-b'
if (Test-Path $b) { Remove-Item $b -Recurse -Force }
New-Item -ItemType Directory -Path $b | Out-Null
Set-Content -Path "$b\wireguard.conf" -Value $DummyConfig
Move-Item $savedExe "$b\wireproxy.exe" -Force
Set-Content "$b\wireproxy.conf" "WGConfig = $($b.Replace('\','/'))/wireguard.conf`r`n`r`n[Socks5]`r`nBindAddress = 127.0.0.1:26350"
Set-Content "$b\start-wireproxy.vbs" "' old launcher"
Set-Content "$b\wireproxy.log" "2026/11/12 Resolving address for i.imgur.com"
$r = Run-Setup $b 26350 @('-Install')
Write-Host (Mask $r.Out)
$gone = @('wireguard.conf', 'wireproxy.conf', 'start-wireproxy.vbs', 'wireproxy.log', 'wireproxy.exe' | Where-Object { Test-Path (Join-Path $b $_) })
Check '1.0 files removed, including its log' ($gone.Count -eq 0) ($gone -join ',')
Check '1.0 config kept as exit 1 on the same port' ((Test-Path "$b\exits\1\wireguard.conf") -and ((Get-Content -Raw "$b\exits\1\wireproxy.conf") -match ':26350'))
Check '1.0 wireproxy reused (no download needed)' ($r.Out -notmatch 'Downloading wireproxy')
Check 'extension and setup copied into the install folder' ((Test-Path "$b\extension\manifest.json") -and (Test-Path "$b\setup\detour-setup.ps1"))
$r = Run-Setup $b 26350 @('-Uninstall')
Check 'uninstall after upgrade removes the folder' (-not (Test-Path $b))

# ---------------------------------------------------------------- nothing outside the sandboxes changed
$after = @(Get-ChildItem $startup | ForEach-Object Name) -join '|'
Check 'real Startup folder untouched' ($before -eq $after) $after
Check 'no Start menu entry created' (-not (Test-Path $programsLink))
Check 'no Settings > Apps entry created' (-not (Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Detour'))

Remove-Item (Split-Path $dummy) -Recurse -Force
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ''
Write-Host "$($results.Count - $failed)/$($results.Count) integration checks passed"
if ($failed) { exit 1 }
