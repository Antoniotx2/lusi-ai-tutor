# Shows how many picture lines every console gets and repairs anything below HD.
param([string]$InstallDir)
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'RetroConsole.psm1') -Force
if (-not $InstallDir) { $InstallDir = Split-Path -Parent $PSScriptRoot }
if (-not (Test-Path -LiteralPath (Join-Path $InstallDir 'Emulators'))) {
    Write-Host "Здесь нет установленной приставки: $InstallDir" -ForegroundColor Red
    exit 2
}
$bad = 0
foreach ($row in @(Test-HdQuality -Root $InstallDir -Fix)) {
    $note = ''
    if ($row.Fixed) { $note = '  (было ниже HD, исправлено)' }
    if ($row.Ok) { Write-Host ('[OK]  {0,-34} {1} строк{2}' -f $row.System, $row.Lines, $note) -ForegroundColor Green }
    else { Write-Host ('[НЕТ] {0,-34} {1} строк' -f $row.System, $row.Lines) -ForegroundColor Red; $bad++ }
}
if ($bad -gt 0) { exit 1 }
exit 0
