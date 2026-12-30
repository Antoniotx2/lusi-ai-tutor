# Offline tests: pwsh tests/Test-Installer.ps1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path -Parent $PSScriptRoot) 'installer'
Import-Module (Join-Path $source 'RetroConsole.psm1') -Force
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('retro-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$script:failed = 0; $script:count = 0
function Check([string]$Name, [bool]$Ok) {
    $script:count++
    if ($Ok) { Write-Host "ok    $Name" } else { $script:failed++; Write-Host "FAIL  $Name" -ForegroundColor Red }
}
function Install([string]$Dir, [string]$Quality) {
    & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $source 'Install.ps1') -InstallDir $Dir -Quality $Quality -ConfigOnly -Unattended | Out-Host
    return $LASTEXITCODE
}
try {
    # Every quality level must reach at least 720 lines on every console.
    foreach ($q in 'HD', 'FullHD', '2K', '4K') {
        $dir = Join-Path $work $q
        $code = (Install $dir $q)[-1]
        $rows = @(Test-HdQuality -Root $dir)
        Check "$q installs without problems" ($code -eq 0)
        Check "$q covers 11 consoles" ($rows.Count -eq 11)
        Check "$q lowest picture is $(($rows | Measure-Object Lines -Minimum).Minimum) lines" (@($rows | Where-Object { $_.Lines -lt 720 }).Count -eq 0)
    }

    # Settings lowered by hand come back to HD, other settings stay.
    $dir = Join-Path $work 'FullHD'
    $ps2 = Join-Path $dir 'Emulators/PCSX2-Qt/inis/PCSX2.ini'
    $ps1 = Join-Path $dir 'Emulators/duckstation/settings.ini'
    $game = Join-Path $dir 'Emulators/PCSX2-Qt/gamesettings/SLUS-00000_ABCD.ini'
    $cfg = Join-Path $dir 'Emulators/RetroArch-Win64/retroarch.cfg'
    Set-IniValue $ps2 'EmuCore/GS' 'upscale_multiplier' '1'
    Set-IniValue $ps2 'EmuCore/GS' 'MyOption' 'keep'
    Set-IniValue $ps1 'GPU' 'ResolutionScale' '0'
    Set-IniValue $game 'EmuCore/GS' 'upscale_multiplier' '1.25'
    Set-IniValue $cfg '' 'video_shader_enable' 'false' -Quote
    Check 'lowered settings are noticed' (@(Test-HdQuality -Root $dir | Where-Object { -not $_.Ok }).Count -eq 8)
    $rows = @(Test-HdQuality -Root $dir -Fix)
    Check 'lowered settings are repaired' (@($rows | Where-Object { -not $_.Ok }).Count -eq 0)
    Check 'PS2 is back at x2' ((Get-IniValue $ps2 'EmuCore/GS' 'upscale_multiplier') -eq '2')
    Check 'per-game PS2 setting is back at x2' ((Get-IniValue $game 'EmuCore/GS' 'upscale_multiplier') -eq '2')
    Check 'unrelated setting is kept' ((Get-IniValue $ps2 'EmuCore/GS' 'MyOption') -eq 'keep')

    # A second run keeps the gamepad layout chosen by the player.
    Set-IniValue $ps2 'Pad1' 'Cross' 'SDL-0/FaceEast'
    Install $dir 'FullHD' | Out-Null
    Check 'own gamepad layout survives reinstall' ((Get-IniValue $ps2 'Pad1' 'Cross') -eq 'SDL-0/FaceEast')
    Check 'chosen quality is applied again' ((Get-IniValue $ps2 'EmuCore/GS' 'upscale_multiplier') -eq '3')

    # Automatic quality choice.
    Check 'GTX 1060 on a Full HD screen gives FullHD' ((Select-Quality 1080 @('Intel(R) HD Graphics 630', 'NVIDIA GeForce GTX 1060')) -eq 'FullHD')
    Check 'GTX 1060 on a 4K TV gives 4K' ((Select-Quality 2160 @('NVIDIA GeForce GTX 1060')) -eq '4K')
    Check 'built-in graphics stay at HD' ((Select-Quality 2160 @('Intel(R) UHD Graphics 620')) -eq 'HD')

    # Downloads: good file accepted, changed file refused.
    $web = Join-Path $work 'web'; $inner = Join-Path $work 'pack/Emu-x64/data'
    New-Item -ItemType Directory -Force -Path $web, $inner | Out-Null
    Set-Content -Path (Join-Path $work 'pack/Emu-x64/emu.exe') -Value 'exe'
    Set-Content -Path (Join-Path $inner 'a.txt') -Value 'a'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $work 'pack'), (Join-Path $web 'emu.zip'))
    $hash = (Get-FileHash (Join-Path $web 'emu.zip') -Algorithm SHA256).Hash
    $package = [pscustomobject]@{ id = 'emu'; title = 'Emu'; version = '1'; urls = @('https://example.invalid/emu.zip'); sha256 = $hash }
    $cache = Join-Path $work 'cache'; New-Item -ItemType Directory -Path $cache | Out-Null
    Copy-Item (Join-Path $web 'emu.zip') (Join-Path $cache 'emu-1.zip')
    $file = Save-Package $package $cache
    Check 'file with the right checksum is accepted' (Test-Path $file)
    $package.sha256 = '0' * 64
    Check 'file with a wrong checksum is refused' (-not (Test-FileHash $file $package))
    $target = Join-Path $work 'Emu'
    Expand-Package $file $target ''
    Check 'archive folder is flattened' ((Test-Path (Join-Path $target 'emu.exe')) -and (Test-Path (Join-Path $target 'data/a.txt')))

    # Package list: every download is HTTPS and has a checksum.
    $list = Get-Content -Raw -Encoding UTF8 (Join-Path $source 'packages.json') | ConvertFrom-Json
    foreach ($p in $list.packages) {
        $sum = ($p.PSObject.Properties['sha256'] -and $p.sha256 -match '^[0-9A-F]{64}$') -or ($p.PSObject.Properties['md5'] -and $p.md5 -match '^[0-9A-F]{32}$')
        Check "$($p.id) uses HTTPS and a checksum" ($sum -and @($p.urls | Where-Object { $_ -notmatch '^https://' }).Count -eq 0)
    }
    $menu = [xml](Get-Content -Raw -Encoding UTF8 (Join-Path $source 'es_systems.xml'))
    Check 'menu lists 15 consoles' (@($menu.systemList.system).Count -eq 15)
}
finally { Remove-Item -LiteralPath $work -Recurse -Force }
Write-Host "$($script:count - $script:failed) of $($script:count) passed"
if ($script:failed) { exit 1 }
