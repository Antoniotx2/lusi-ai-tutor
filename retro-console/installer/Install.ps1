# Installs the emulators, the common menu and settings that never go below HD.
# Run through INSTALL.bat. Works in Windows PowerShell 5.1.
param(
    [string]$InstallDir,
    [ValidateSet('Auto', 'HD', 'FullHD', '2K', '4K')][string]$Quality = 'Auto',
    [switch]$Unattended,
    [switch]$AutoStart,
    # For tests: only write folders and settings, without downloads and Windows-specific steps.
    [switch]$ConfigOnly
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'RetroConsole.psm1') -Force
$problems = New-Object System.Collections.ArrayList

function Write-Step([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }
function Add-Problem([string]$Text) { [void]$problems.Add($Text); Write-Host "  ! $Text" -ForegroundColor Yellow }

function Get-DefaultFolder {
    # PS2 discs take 4-8 GB each, so prefer the fixed disk with the most free space.
    $disk = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Sort-Object FreeSpace -Descending | Select-Object -First 1
    return (Join-Path ($disk.DeviceID + '\') 'RetroConsole')
}

function Install-VCRuntime {
    $key = 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    if (Test-Path $key) {
        $info = Get-ItemProperty $key
        if ($info.Installed -eq 1 -and $info.Minor -ge 44) { Write-Host '  Уже установлены.'; return }
    }
    $file = Join-Path $downloads 'vc_redist.x64.exe'
    Save-Url 'https://aka.ms/vs/17/release/vc_redist.x64.exe' $file
    $sign = Get-AuthenticodeSignature -LiteralPath $file
    if ($sign.Status -ne 'Valid' -or $sign.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        Remove-Item -LiteralPath $file -Force
        throw 'У файла нет подписи Microsoft, я его не запускал.'
    }
    Write-Host '  Windows спросит разрешение, нажмите "Да".'
    $run = Start-Process -FilePath $file -ArgumentList '/install', '/passive', '/norestart' -Wait -PassThru
    if (@(0, 1638, 3010) -notcontains $run.ExitCode) { throw "Установщик Microsoft вернул код $($run.ExitCode)." }
}

function Install-Cores {
    param($Cores, [string]$Folder)
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    foreach ($core in $Cores.items) {
        $dll = Join-Path $Folder $core.file
        if (Test-Path -LiteralPath $dll) { Write-Host "  $($core.title): уже есть"; continue }
        Write-Host "  $($core.title)"
        $zip = Join-Path $downloads ($core.file + '.zip')
        try {
            Save-Url ($Cores.baseUrl + $core.file + '.zip') $zip
            Expand-Package $zip "$dll.dir" ''
            Move-Item -LiteralPath (Join-Path "$dll.dir" $core.file) -Destination $dll -Force
            Remove-Item -LiteralPath "$dll.dir" -Recurse -Force
        }
        catch { Add-Problem "$($core.title): не установлено. $($_.Exception.Message)" }
    }
}

function Set-GpuPreference([string]$Exe) {
    # Same switch as Settings > Display > Graphics > High performance.
    $key = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -Path $key -Name $Exe -Value 'GpuPreference=2;' -PropertyType String -Force | Out-Null
}

function New-Shortcut([string]$LinkPath) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($LinkPath)
    $link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $InstallDir 'installer\Start.ps1')
    $link.WorkingDirectory = $InstallDir
    $link.IconLocation = (Join-Path $InstallDir 'ES-DE\ES-DE.exe') + ',0'
    $link.WindowStyle = 7
    $link.Save()
}

Write-Host 'РЕТРО-ПРИСТАВКА: установка' -ForegroundColor Green
Write-Host 'Все игры настраиваются не ниже HD (720 строк).'

# --- Computer -------------------------------------------------------------------------------
$gpus = @(); $height = 1080
if (-not $ConfigOnly) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not [Environment]::Is64BitOperatingSystem) { throw 'Нужна 64-разрядная Windows.' }
    if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'Нужна Windows 10 версии 1809 или новее. Обновите Windows.' }
    $cards = @(Get-CimInstance Win32_VideoController)
    $gpus = @($cards | ForEach-Object { $_.Name })
    $height = ($cards | Where-Object { $_.CurrentVerticalResolution } | Measure-Object CurrentVerticalResolution -Maximum).Maximum
    if (-not $height) { $height = 1080 }
    Write-Host "  Видеокарта: $($gpus -join ', ')"
    Write-Host "  Экран: $height строк"
}
if ($Quality -eq 'Auto') { $Quality = Select-Quality -ScreenHeight $height -GpuNames $gpus }
$profileValues = Get-QualityProfile $Quality
Write-Host "  Качество: $Quality"

# --- Folder ---------------------------------------------------------------------------------
if (-not $InstallDir) {
    $InstallDir = Get-DefaultFolder
    if (-not $Unattended) {
        $answer = Read-Host "Куда установить? Enter = $InstallDir"
        if ($answer.Trim()) { $InstallDir = $answer.Trim().Trim('"') }
    }
}
if (-not $ConfigOnly) {
    $drive = [System.IO.Path]::GetPathRoot($InstallDir)
    $free = (New-Object System.IO.DriveInfo $drive).AvailableFreeSpace / 1GB
    if ($free -lt 6) { throw ("На диске {0} свободно {1:N1} ГБ, нужно хотя бы 6 ГБ." -f $drive, $free) }
}
$InstallDir = [System.IO.Path]::GetFullPath($InstallDir)
$downloads = Join-Path $InstallDir 'downloads'
foreach ($name in 'downloads', 'Emulators', 'BIOS/PS1', 'BIOS/PS2', 'BIOS/RetroArch') { New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $name) | Out-Null }
$copy = Join-Path $InstallDir 'installer'
if ([System.IO.Path]::GetFullPath($PSScriptRoot) -ne $copy) {
    New-Item -ItemType Directory -Force -Path $copy | Out-Null
    Copy-Item -Path (Join-Path $PSScriptRoot '*') -Destination $copy -Recurse -Force
}
$list = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot 'packages.json') | ConvertFrom-Json

# --- Programs -------------------------------------------------------------------------------
if (-not $ConfigOnly) {
    Write-Step 'Библиотеки Microsoft Visual C++'
    try { Install-VCRuntime } catch { Add-Problem "Библиотеки Visual C++: $($_.Exception.Message)" }

    $sevenZip = ''
    foreach ($package in $list.packages) {
        Write-Step $package.title
        $target = Get-CleanPath $InstallDir $package.target
        $exe = Join-Path $target $package.exe
        $mark = Join-Path $target '.installed-version'
        try {
            $same = (Test-Path -LiteralPath $exe) -and (Test-Path -LiteralPath $mark) -and ((Get-Content -Raw -LiteralPath $mark).Trim() -eq $package.version)
            if ($same) { Write-Host '  Уже установлено.' }
            else {
                $file = Save-Package $package $downloads
                if ($package.kind -eq 'tool') {
                    New-Item -ItemType Directory -Force -Path $target | Out-Null
                    Copy-Item -LiteralPath $file -Destination $exe -Force
                }
                else {
                    Write-Host '  Распаковываю...'
                    Expand-Package $file $target $sevenZip
                }
                if (-not (Test-Path -LiteralPath $exe)) { throw "в архиве нет файла $($package.exe)" }
                Set-Content -LiteralPath $mark -Value $package.version -Encoding ASCII
                Write-Host '  Готово.' -ForegroundColor Green
            }
            if ($package.kind -eq 'tool') { $sevenZip = $exe } else { Set-GpuPreference $exe }
        }
        catch { Add-Problem "$($package.title): $($_.Exception.Message)" }
    }
    Write-Step 'Модули для 2D-консолей и Nintendo 64'
    Install-Cores $list.cores (Join-Path $InstallDir $list.cores.target)
}

# --- Settings -------------------------------------------------------------------------------
Write-Step 'Настройки качества и геймпада'
Set-AllConfigs $InstallDir $profileValues (Join-Path $InstallDir 'installer')
$menu = [xml](Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $InstallDir 'installer/es_systems.xml'))
$hint = @('Кладите игры в папку своей консоли:', '')
foreach ($system in $menu.systemList.system) {
    New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir "ROMs/$($system.name)") | Out-Null
    $hint += ('  {0,-14} {1}' -f $system.name, $system.fullname)
}
$hint += @('', 'BIOS со своих консолей:', '  PlayStation 1  -> папка BIOS\PS1', '  PlayStation 2  -> папка BIOS\PS2', '', 'Остальным консолям BIOS не нужен.')
[System.IO.File]::WriteAllLines((Join-Path $InstallDir 'ROMs/README.txt'), [string[]]$hint, (New-Object System.Text.UTF8Encoding($true)))
Write-Host '  Готово.' -ForegroundColor Green

if (-not $ConfigOnly) {
    New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Retro Console.lnk')
    if ($AutoStart) { New-Shortcut (Join-Path ([Environment]::GetFolderPath('Startup')) 'Retro Console.lnk') }
}

# --- Result ---------------------------------------------------------------------------------
Write-Step 'Проверка: не ниже HD'
$report = @(Test-HdQuality -Root $InstallDir -Fix)
foreach ($row in $report) {
    if ($row.Ok) { Write-Host ('  [OK]  {0,-22} {1} строк' -f $row.System, $row.Lines) -ForegroundColor Green }
    else { Write-Host ('  [НЕТ] {0,-22} {1} строк' -f $row.System, $row.Lines) -ForegroundColor Red; Add-Problem "$($row.System): ниже HD" }
}
Write-Host ''
if ($problems.Count -gt 0) {
    Write-Host 'Установка закончена, но есть проблемы:' -ForegroundColor Yellow
    foreach ($p in $problems) { Write-Host "  - $p" -ForegroundColor Yellow }
    Write-Host 'Запустите INSTALL.bat ещё раз: уже установленное пропустится.' -ForegroundColor Yellow
    exit 1
}
Write-Host 'Всё готово!' -ForegroundColor Green
Write-Host "Игры:   $(Join-Path $InstallDir 'ROMs')"
Write-Host "BIOS:   $(Join-Path $InstallDir 'BIOS')"
Write-Host 'Запуск: значок "Retro Console" на рабочем столе.'
exit 0
