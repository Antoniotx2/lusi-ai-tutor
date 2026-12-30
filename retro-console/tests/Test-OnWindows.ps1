# Starts each installed emulator on Windows, takes a screenshot and checks that HD settings survive.
param([string]$InstallDir = 'C:\RetroConsole', [string]$Output = 'shots')
Set-StrictMode -Version 2.0
Import-Module (Join-Path $InstallDir 'installer\RetroConsole.psm1') -Force
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force -Path $Output | Out-Null
$failed = 0

function Save-Screen([string]$Name) {
    $area = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bitmap = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
    $bitmap.Save((Join-Path (Resolve-Path $Output) "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose(); $bitmap.Dispose()
}

$emulators = @(
    @('pcsx2', 'Emulators\PCSX2-Qt\pcsx2-qt.exe', ''),
    @('duckstation', 'Emulators\duckstation\duckstation-qt-x64-ReleaseLTCG.exe', ''),
    @('ppsspp', 'Emulators\PPSSPP\PPSSPPWindows64.exe', '--windowed'),
    @('flycast', 'Emulators\flycast\flycast.exe', ''),
    @('dolphin', 'Emulators\Dolphin-x64\Dolphin.exe', ''),
    @('es-de', 'ES-DE\ES-DE.exe', ''),
    @('retroarch', 'Emulators\RetroArch-Win64\retroarch.exe',
        ('--verbose --log-file "{0}\retroarch.log" -L "{1}\Emulators\RetroArch-Win64\cores\mesen_libretro.dll" "{2}"' -f (Resolve-Path $Output), $InstallDir, (Join-Path $PSScriptRoot 'pattern.nes'))))
foreach ($e in $emulators) {
    $exe = Join-Path $InstallDir $e[1]
    if (-not (Test-Path -LiteralPath $exe)) { Write-Host "FAIL  $($e[0]): not installed"; $failed++; continue }
    $start = @{ FilePath = $exe; WorkingDirectory = (Split-Path -Parent $exe); PassThru = $true }
    if ($e[2]) { $start.ArgumentList = $e[2] }
    $process = Start-Process @start
    Start-Sleep -Seconds 12
    Save-Screen $e[0]
    if ($process.HasExited) { Write-Host "note  $($e[0]): closed by itself, exit code $($process.ExitCode)" }
    else {
        Write-Host "ok    $($e[0]): running, window '$((Get-Process -Id $process.Id).MainWindowTitle)'"
        [void]$process.CloseMainWindow()
        if (-not $process.WaitForExit(4000)) { Stop-Process -Id $process.Id -Force }
    }
}
foreach ($row in @(Test-HdQuality -Root $InstallDir)) {
    if ($row.Ok) { Write-Host "ok    $($row.System): $($row.Lines)" } else { Write-Host "FAIL  $($row.System): $($row.Lines)"; $failed++ }
}
foreach ($file in 'Emulators\PCSX2-Qt\inis\PCSX2.ini', 'Emulators\duckstation\settings.ini', 'Emulators\flycast\emu.cfg', 'Emulators\Dolphin-x64\User\Config\GFX.ini', 'ES-DE\ES-DE\logs\es_log.txt') {
    $path = Join-Path $InstallDir $file
    if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination (Join-Path $Output ((Split-Path -Leaf $path) + '.txt')) }
}
if ($failed) { exit 1 }
exit 0
