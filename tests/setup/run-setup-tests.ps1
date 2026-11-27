# Runs the Detour setup tests: unit tests and the helper's tests (both with a stand-in NordVPN
# API on localhost), then the integration run (real pinned downloads, a real Tor exit, sandbox
# folders and ports 26344+). Nothing outside %TEMP%\detour-tests is touched; the checks confirm that.
# -UnitOnly runs just the unit tests (no downloads).
param([switch]$UnitOnly)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$python = (Get-Command python -ErrorAction Stop).Source
$mockOut = Join-Path $env:TEMP 'detour-tests-nord-mock.log'
$mock = Start-Process -FilePath $python -ArgumentList '-I', "`"$here\nord_mock.py`"", '18777' -PassThru -WindowStyle Hidden -RedirectStandardOutput $mockOut
$failed = $false
try {
    Start-Sleep -Milliseconds 800
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\test_setup_unit.ps1" -MockPort 18777
    if ($LASTEXITCODE) { $failed = $true }
    if (-not $UnitOnly) {
        # The helper, spoken to the way a browser does (also uses the stand-in API).
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\test_helper.ps1" -MockPort 18777
        if ($LASTEXITCODE) { $failed = $true }
    }
} finally {
    Stop-Process -Id $mock.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
    Remove-Item -LiteralPath $mockOut -Force -ErrorAction SilentlyContinue
}
if (-not $UnitOnly) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\test_setup_integration.ps1"
    if ($LASTEXITCODE) { $failed = $true }
}
# The sandboxes are gone by now; remove their (empty) parent folder too.
$scratch = Join-Path $env:TEMP 'detour-tests'
if ((Test-Path -LiteralPath $scratch) -and -not (Get-ChildItem -LiteralPath $scratch -Force)) { Remove-Item -LiteralPath $scratch -Force }
if ($failed) { exit 1 }
