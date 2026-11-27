# Unit tests for detour-setup.ps1: loads its functions by dot-sourcing (which skips the main
# block), points everything at a sandbox folder and checks the pieces that don't need a VPN.
param(
    [string]$Script = (Join-Path $PSScriptRoot '..\..\setup\detour-setup.ps1'),
    [string]$Sandbox = (Join-Path $env:TEMP 'detour-tests\unit'),
    [int]$MockPort = 18777
)

$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $results.Add(@{ Name = $Name; Ok = $Ok })
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0}  {1}{2}" -f $tag, $Name, $(if ($Detail) { "  [$Detail]" } else { '' }))
}
function Throws([scriptblock]$Block) { try { & $Block | Out-Null; return $false } catch { return $true } }

if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Sandbox | Out-Null
. $Script -InstallDir $Sandbox -FirstPort 26360 -NoAutostart -NoShortcuts -NoBrowser -Yes -NordApi "http://127.0.0.1:$MockPort"

$key = 'td0onzPFO7fkAvAAWy9D5pySyNa9rrAbBhFEiL7I5G8='
$pub = 'oRcXzehVdTka0vN2uhBAQJr2y9cvjzdxgT68Iv/iPGM='

# --- WireGuard parsing and clean-up
$proton = @"
[Interface]
# Key for Detour test
# Bouncing = 5
# NetShield = 1
PrivateKey = $key
Address = 10.2.0.2/32, 2a07:b944::2:2/128
DNS = 10.2.0.1

[Peer]
# US-FREE#34
PublicKey = $pub
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 192.0.2.10:51820
"@
$r = ConvertFrom-WireGuardText $proton 'proton'
Check 'Proton-style file: keeps keys, addresses, DNS and endpoint' (($r.Text -match "PrivateKey = $([regex]::Escape($key))") -and ($r.Text -match 'Address = 10\.2\.0\.2/32, 2a07:b944::2:2/128') -and ($r.Text -match 'DNS = 10\.2\.0\.1') -and ($r.Text -match 'Endpoint = 192\.0\.2\.10:51820') -and -not $r.AddedDns)
Check 'Proton-style file: comments are dropped' ($r.Text -notmatch '#')

$noDns = $proton -replace 'DNS = 10\.2\.0\.1\r?\n', ''
$r = ConvertFrom-WireGuardText $noDns 'nodns'
Check 'file without DNS gets one (so lookups go through the VPN)' ($r.AddedDns -and $r.Text -match 'DNS = 1\.1\.1\.1')

$hooks = $proton -replace '(DNS = 10\.2\.0\.1)', "`$1`nPostUp = powershell -c calc.exe`nPreDown = del C:\x`nTable = off"
$r = ConvertFrom-WireGuardText $hooks 'hooks'
Check 'PostUp/PreDown script lines are removed' ($r.Hooks -and $r.Text -notmatch 'PostUp|PreDown|calc|Table')

$hostDns = $proton -replace 'DNS = 10\.2\.0\.1', 'DNS = 10.2.0.1, corp.example'
$r = ConvertFrom-WireGuardText $hostDns 'searchdomain'
Check 'DNS search domains are dropped, IPs kept' ($r.Text -match 'DNS = 10\.2\.0\.1\r?\n')

$v6 = $proton -replace 'Endpoint = 192\.0\.2\.10:51820', 'Endpoint = [2001:db8::1]:51820'
Check 'IPv6 endpoint accepted' (-not (Throws { ConvertFrom-WireGuardText $v6 'v6' }))
$twoPeers = $proton + "`n[Peer]`nPublicKey = $pub`nEndpoint = 192.0.2.11:51820`n"
Check 'two servers in one file rejected' (Throws { ConvertFrom-WireGuardText $twoPeers 'two' })
Check 'bad private key rejected' (Throws { ConvertFrom-WireGuardText ($proton -replace [regex]::Escape($key), 'not-a-key=') 'badkey' })
Check 'endpoint port over 65535 rejected' (Throws { ConvertFrom-WireGuardText ($proton -replace ':51820', ':70000') 'badport' })
Check 'endpoint with spaces or ; rejected' (Throws { ConvertFrom-WireGuardText ($proton -replace '192\.0\.2\.10:51820', '192.0.2.10:51820; calc') 'inject' })
Check 'non-WireGuard text rejected' (Throws { ConvertFrom-WireGuardText 'hello world' 'junk' })
Check 'empty file rejected' (Throws { ConvertFrom-WireGuardText '' 'empty' })

# --- zip files
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipDir = Join-Path $Sandbox 'zips'
New-Item -ItemType Directory -Path $zipDir | Out-Null
function New-Zip([string]$Name, [int]$Count) {
    $src = Join-Path $zipDir "$Name-src"
    New-Item -ItemType Directory -Path $src | Out-Null
    for ($i = 1; $i -le $Count; $i++) { [IO.File]::WriteAllText((Join-Path $src "us-nyc-wg-00$i.conf"), ($proton -replace '192\.0\.2\.10', "192.0.2.$i")) }
    $zip = Join-Path $zipDir "$Name.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($src, $zip)
    return Get-Item $zip
}
$c = @(Read-ConfigCandidates (New-Zip 'two' 2) 5)
Check 'zip with 2 configs gives 2 candidates' ($c.Count -eq 2 -and $c[0].Name -eq 'us-nyc-wg-001')
$c = @(Read-ConfigCandidates (New-Zip 'many' 7) 5)
Check 'zip with more configs than free slots is skipped' ($c.Count -eq 0)

# --- launcher
$fake = @{ exits = @(
    [pscustomobject]@{ n = 1; port = 26360; kind = 'wireguard'; provider = 'proton'; label = 'Proton VPN a' },
    [pscustomobject]@{ n = 3; port = 26362; kind = 'tor'; provider = 'tor'; label = 'Tor' }
) }
Write-Launcher $fake
$vbs = [IO.File]::ReadAllText($Launcher)
Check 'launcher starts wireproxy silently with its own config' ($vbs.Contains('-s -c ""' + (Join-Path (Get-ExitDir 1) 'wireproxy.conf') + '""') -and $vbs.Contains(', 0, False'))
Check 'launcher starts Tor with absolute config paths' ($vbs.Contains('-f ""' + (Join-Path (Get-ExitDir 3) 'torrc') + '""'))
Check 'launcher never redirects output to a log file' ($vbs -notmatch '>|\.log')
Check 'launcher starts programs directly, with no shell' ($vbs -notmatch 'cmd(\.exe)?\s')

# --- picking up downloads (the keyboard is stood in for; nothing is pressed)
$DownloadsDir = Join-Path $Sandbox 'downloads'
New-Item -ItemType Directory -Path $DownloadsDir | Out-Null
Set-Content (Join-Path $DownloadsDir 'old.conf') $proton
(Get-Item (Join-Path $DownloadsDir 'old.conf')).LastWriteTime = (Get-Date).AddHours(-1)
Set-Content (Join-Path $DownloadsDir 'half.conf.crdownload') $proton
Set-Content (Join-Path $DownloadsDir 'wg-US-FREE-1.conf') $proton
function Read-KeyIfAny { $null }
$picked = @(Wait-ForConfigFiles 1)
Check 'Downloads watcher picks up a new .conf, not older files or unfinished downloads' ($picked.Count -eq 1 -and $picked[0].Name -eq 'wg-US-FREE-1.conf') (($picked | ForEach-Object Name) -join ',')

# --- the "add Detour to your browser" page
Check 'HTML escaping for the guide page' ((ConvertTo-Html 'a&b<c>"d') -eq 'a&amp;b&lt;c&gt;&quot;d')
$found = Find-Browsers
if ($found.List.Count) {
    Show-BrowserSteps
    $guide = Join-Path $SetupDir 'browser-steps.html'
    $html = if (Test-Path $guide) { [IO.File]::ReadAllText($guide) } else { '' }
    Check 'browser guide names the browser, its extensions page and the folder' ($html.Contains($found.List[0].Page) -and $html.Contains($found.List[0].Name) -and $html.Contains((ConvertTo-Html $ExtensionDir)) -and $html -notmatch '\{\{') $found.List[0].Name
} else {
    Write-Host 'SKIP  browser guide (no Chromium browser on this PC)'
}

# --- NordVPN, against the local stand-in API
function Test-Interactive { $true }
function Read-Secret { 'test-token-123' }
$script:answers = New-Object System.Collections.Queue
foreach ($a in 'netherl', '2') { $script:answers.Enqueue($a) }
function Read-Host { param([string]$Prompt) $script:answers.Dequeue() }
function Install-Wireproxy { }   # tested by the integration run
function Invoke-Native([string]$File, [string[]]$Arguments) { @{ Code = 0; Output = 'Config OK' } }
$m = @{ version = '1.1.0'; exits = @() }
$res = Add-NordExits $m
$files = @(1, 2 | ForEach-Object { Join-Path (Get-ExitDir $_) 'wireguard.conf' })
$ok = ($res.Added.Count -eq 2) -and (Test-Path $files[0]) -and (Test-Path $files[1])
Check 'NordVPN: token gives 2 exits in the chosen country' $ok "added $($res.Added.Count)"
if ($ok) {
    $t = [IO.File]::ReadAllText($files[0])
    Check 'NordVPN: escaped slash in the key is undone' ($t -match 'PrivateKey = aGVsbG8gZGV0b3VyIHRlc3Qga2V5IGhlcmUgMTIzNDU=')
    Check 'NordVPN: address, DNS, endpoint and keepalive set' (($t -match 'Address = 10\.5\.0\.2/32') -and ($t -match 'DNS = 103\.86\.96\.100') -and ($t -match 'Endpoint = 198\.51\.100\.10:51820') -and ($t -match 'PersistentKeepalive = 25'))
    Check 'NordVPN: labels name the servers' ((@($m.exits | ForEach-Object label) -join ',') -eq 'NordVPN nl900.nordvpn.com,NordVPN nl901.nordvpn.com')
}
function Read-Secret { 'wrong-token' }
$err = ''
try { Add-NordExits @{ version = '1.1.0'; exits = @() } | Out-Null } catch { $err = $_.Exception.Message }
Check 'NordVPN: a rejected token gives a clear message' ($err -match 'did not accept that token') $err
Check 'NordVPN: only https API addresses are allowed' (Throws { $NordApi = 'http://example.com'; Invoke-NordApi '/v1/servers/countries' })

$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ''
Write-Host "$($results.Count - $failed)/$($results.Count) unit checks passed"
Remove-Item $Sandbox -Recurse -Force
if ($failed) { exit 1 }
