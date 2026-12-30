# Opens the menu. Before that, puts back HD if any emulator setting was lowered.
Set-StrictMode -Version 2.0
$root = Split-Path -Parent $PSScriptRoot
try {
    Import-Module (Join-Path $PSScriptRoot 'RetroConsole.psm1') -Force
    Test-HdQuality -Root $root -Fix | Out-Null
}
catch { Add-Content -LiteralPath (Join-Path $root 'start-errors.log') -Value "$(Get-Date -Format s) $($_.Exception.Message)" -Encoding UTF8 }
$menu = Join-Path $root 'ES-DE\ES-DE.exe'
if (Test-Path -LiteralPath $menu) { Start-Process -FilePath $menu -WorkingDirectory (Split-Path -Parent $menu) }
else { Start-Process -FilePath (Join-Path $root 'Emulators') }
