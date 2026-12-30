# Shared functions for the installer, the HD check and the launcher.
# Must stay compatible with Windows PowerShell 5.1 (the version built into Windows 10/11).
Set-StrictMode -Version 2.0

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------- INI files --
# Emulator configs are all "[section]" + "key = value"; RetroArch uses no sections and quotes values.

function Read-IniLines {
    param([string]$Path)
    $list = New-Object 'System.Collections.Generic.List[string]'
    if (Test-Path -LiteralPath $Path) {
        foreach ($line in [System.IO.File]::ReadAllLines($Path)) { $list.Add($line) }
    }
    return , $list
}

function Write-IniLines {
    param([string]$Path, [System.Collections.Generic.List[string]]$Lines)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllLines($Path, $Lines, $script:Utf8NoBom)
}

function Find-IniSection {
    # Returns first and last+1 line numbers of the section body, or $null when it is missing.
    param([System.Collections.Generic.List[string]]$Lines, [string]$Section)
    $start = -1
    if ($Section -eq '') { $start = 0 }
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*\[(.+)\]\s*$') {
            if ($start -ge 0) { return @($start, $i) }
            if ($Matches[1] -eq $Section) { $start = $i + 1 }
        }
    }
    if ($start -ge 0) { return @($start, $Lines.Count) }
    return $null
}

function Test-IniKey {
    param([string]$Line, [string]$Key)
    return ($Line -match ('^\s*' + [regex]::Escape($Key) + '\s*='))
}

function Get-IniValue {
    param([string]$Path, [string]$Section, [string]$Key)
    $lines = Read-IniLines $Path
    $range = Find-IniSection $lines $Section
    if ($null -eq $range) { return $null }
    for ($i = $range[0]; $i -lt $range[1]; $i++) {
        if (Test-IniKey $lines[$i] $Key) {
            return $lines[$i].Substring($lines[$i].IndexOf('=') + 1).Trim().Trim('"')
        }
    }
    return $null
}

function Set-IniValue {
    # Several values write the key several times (used for "keyboard or gamepad" bindings).
    param([string]$Path, [string]$Section, [string]$Key, [string[]]$Value, [switch]$Quote, [switch]$OnlyIfMissing)
    if ($OnlyIfMissing -and ($null -ne (Get-IniValue $Path $Section $Key))) { return }
    $lines = Read-IniLines $Path
    $range = Find-IniSection $lines $Section
    if ($null -eq $range) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add("[$Section]")
        $range = @($lines.Count, $lines.Count)
    }
    $at = -1
    for ($i = $range[1] - 1; $i -ge $range[0]; $i--) {
        if (Test-IniKey $lines[$i] $Key) { $lines.RemoveAt($i); $at = $i }
    }
    if ($at -lt 0) {
        $at = $range[1]
        while ($at -gt $range[0] -and $lines[$at - 1].Trim() -eq '') { $at-- }
    }
    foreach ($v in $Value) {
        if ($Quote) { $text = '{0} = "{1}"' -f $Key, $v } else { $text = '{0} = {1}' -f $Key, $v }
        $lines.Insert($at, $text)
        $at++
    }
    Write-IniLines $Path $lines
}

# ------------------------------------------------------------------ Quality --

function Get-QualityProfile {
    # Values are the raw emulator settings. "HD" is the floor: nothing may go below it.
    param([ValidateSet('HD', 'FullHD', '2K', '4K')][string]$Name)
    switch ($Name) {
        'HD'     { return @{ Name = 'HD';     PS1 = 3; PS2 = 2; PSP = 3; Dreamcast = 960;  N64 = '960x720';   GameCube = 2 } }
        'FullHD' { return @{ Name = 'FullHD'; PS1 = 5; PS2 = 3; PSP = 4; Dreamcast = 1440; N64 = '1440x1080'; GameCube = 3 } }
        '2K'     { return @{ Name = '2K';     PS1 = 6; PS2 = 4; PSP = 6; Dreamcast = 1440; N64 = '1920x1440'; GameCube = 3 } }
        '4K'     { return @{ Name = '4K';     PS1 = 9; PS2 = 4; PSP = 8; Dreamcast = 2160; N64 = '2880x2160'; GameCube = 4 } }
    }
}

function Select-Quality {
    # Screen height decides the level; without a separate graphics card stay at the HD floor.
    param([int]$ScreenHeight, [string[]]$GpuNames)
    $fast = @($GpuNames | Where-Object { $_ -match 'GeForce|RTX|GTX|Radeon RX|Arc' }).Count -gt 0
    if (-not $fast) { return 'HD' }
    if ($ScreenHeight -ge 2160) { return '4K' }
    if ($ScreenHeight -ge 1440) { return '2K' }
    return 'FullHD'
}

# ---------------------------------------------------------------- Downloads --

function Test-FileHash {
    param([string]$Path, $Package)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    if ($Package.PSObject.Properties['sha256']) {
        return ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Package.sha256)
    }
    if ($Package.PSObject.Properties['md5']) {
        return ((Get-FileHash -LiteralPath $Path -Algorithm MD5).Hash -eq $Package.md5)
    }
    return $false
}

function Save-Url {
    param([string]$Url, [string]$Path)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $part = "$Path.part"
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    for ($try = 1; $try -le 4; $try++) {
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
        $ok = $false
        try {
            if ($curl) {
                & $curl.Source -L --fail --connect-timeout 20 --progress-bar -o $part $Url
                $ok = ($LASTEXITCODE -eq 0)
            }
            else {
                $old = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
                try { Invoke-WebRequest -Uri $Url -OutFile $part -UseBasicParsing } finally { $ProgressPreference = $old }
                $ok = $true
            }
        }
        catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor DarkYellow }
        if ($ok -and (Test-Path -LiteralPath $part)) {
            Move-Item -LiteralPath $part -Destination $Path -Force
            return
        }
        if ($try -lt 4) {
            Write-Host "    Не скачалось, пробую ещё раз ($try из 3)..." -ForegroundColor DarkYellow
            Start-Sleep -Seconds (3 * $try)
        }
    }
    throw "Не удалось скачать $Url"
}

function Save-Package {
    # Downloads a pinned package and refuses any file whose checksum differs.
    param($Package, [string]$Folder)
    foreach ($url in $Package.urls) {
        $file = Join-Path $Folder ($Package.id + '-' + $Package.version + [System.IO.Path]::GetExtension(([uri]$url).AbsolutePath))
        if (Test-FileHash $file $Package) { return $file }
        try { Save-Url $url $file } catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor DarkYellow; continue }
        if (Test-FileHash $file $Package) { return $file }
        Remove-Item -LiteralPath $file -Force
        Write-Host '    Контрольная сумма не совпала, файл удалён.' -ForegroundColor Yellow
    }
    throw "Не удалось скачать $($Package.title)"
}

function Expand-Package {
    param([string]$Archive, [string]$Destination, [string]$SevenZip)
    $temp = "$Destination.unpack"
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    $stream = [System.IO.File]::OpenRead($Archive)
    try { $first = $stream.ReadByte(); $second = $stream.ReadByte() } finally { $stream.Close() }
    if ($first -eq 0x50 -and $second -eq 0x4B) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($Archive, $temp)
    }
    else {
        & $SevenZip x $Archive "-o$temp" -y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Архив не распаковался: $Archive" }
    }
    # Many archives wrap everything in one top folder; the emulator must sit directly in $Destination.
    $source = $temp
    $items = @(Get-ChildItem -LiteralPath $temp -Force)
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $source = $items[0].FullName }
    if (-not (Test-Path -LiteralPath $Destination)) { New-Item -ItemType Directory -Force -Path $Destination | Out-Null }
    Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $Destination -Recurse -Force
    Remove-Item -LiteralPath $temp -Recurse -Force
}

# ------------------------------------------------------------ Configuration --

function Get-CleanPath {
    # GetFullPath also turns "/" into "\" on Windows, which registry entries and some emulators need.
    param([string]$Root, [string]$Child)
    return [System.IO.Path]::GetFullPath((Join-Path $Root $Child))
}

$script:SpriteCores = @('Mesen', 'Snes9x', 'Genesis Plus GX', 'Gambatte', 'mGBA')
$script:N64Options = 'Emulators/RetroArch-Win64/config/Mupen64Plus-Next/Mupen64Plus-Next.opt'
$script:RetroArchCfg = 'Emulators/RetroArch-Win64/retroarch.cfg'

# DuckStation itself turns upscaling off for these discs because it breaks their picture
# (Constructor, Defcon 5, Slam 'n Jam '96, Street Fighter Collection 1-2, True Pinball, Worms Pinball, The X-Files).
$script:PS1NativeOnly = @(
    'SLES-00927', 'SLES-01428', 'SLES-00081', 'SLES-00149', 'SLES-00148', 'SLES-00146', 'SLPS-00275', 'SLES-00147',
    'SLUS-00009', 'SLUS-00022', 'SLES-00998', 'SLES-10998', 'SLPM-80154', 'SLPS-00800', 'SLPS-00801', 'SLUS-00423',
    'SLUS-00584', 'SLES-01721', 'SLUS-00746', 'SLPS-00365', 'SLES-00052', 'SLUS-00337', 'SLES-00483', 'SCES-01565',
    'SCES-11565', 'SCES-21565', 'SCES-31565', 'SCES-01566', 'SCES-11566', 'SCES-21566', 'SCES-31566', 'SCES-01567',
    'SCES-11567', 'SCES-21567', 'SCES-31567', 'SCES-01568', 'SCES-11568', 'SCES-21568', 'SCES-31568', 'SCES-01569',
    'SCES-11569', 'SCES-21569', 'SCES-31569', 'SLUS-00915', 'SLUS-00949', 'SLUS-00950', 'SLUS-00951')

function Set-PadBindings {
    # Writes SDL gamepad bindings unless the player already has a pad configured.
    param([string]$Path, [string]$Type, [hashtable]$Face)
    foreach ($n in 1, 2) {
        if ($null -ne (Get-IniValue $Path "Pad$n" 'Type')) { continue }
        $pad = 'SDL-' + ($n - 1)
        $map = @{
            Type = $Type
            Up = "$pad/DPadUp"; Down = "$pad/DPadDown"; Left = "$pad/DPadLeft"; Right = "$pad/DPadRight"
            Cross = "$pad/$($Face.South)"; Circle = "$pad/$($Face.East)"; Square = "$pad/$($Face.West)"; Triangle = "$pad/$($Face.North)"
            Select = "$pad/Back"; Start = "$pad/Start"
            L1 = "$pad/LeftShoulder"; R1 = "$pad/RightShoulder"; L2 = "$pad/+LeftTrigger"; R2 = "$pad/+RightTrigger"
            L3 = "$pad/LeftStick"; R3 = "$pad/RightStick"
            LUp = "$pad/-LeftY"; LDown = "$pad/+LeftY"; LLeft = "$pad/-LeftX"; LRight = "$pad/+LeftX"
            RUp = "$pad/-RightY"; RDown = "$pad/+RightY"; RLeft = "$pad/-RightX"; RRight = "$pad/+RightX"
            LargeMotor = "$pad/LargeMotor"; SmallMotor = "$pad/SmallMotor"
        }
        foreach ($key in ($map.Keys | Sort-Object)) { Set-IniValue $Path "Pad$n" $key $map[$key] }
        if ($n -eq 1) {
            # Keyboard fallback for the first player.
            $keys = @{ Up = 'Up'; Down = 'Down'; Left = 'Left'; Right = 'Right'; Cross = 'K'; Circle = 'L'; Square = 'J'; Triangle = 'I'; Start = 'Return'; Select = 'Backspace' }
            foreach ($key in $keys.Keys) { Set-IniValue $Path 'Pad1' $key @($map[$key], "Keyboard/$($keys[$key])") }
        }
    }
}

function Set-RetroArchConfig {
    param([string]$Root, [hashtable]$Quality, [string]$ShaderSource)
    $dir = Join-Path $Root 'Emulators/RetroArch-Win64'
    $cfg = Join-Path $Root $script:RetroArchCfg
    if (-not (Test-Path -LiteralPath $cfg)) {
        $default = Join-Path $dir 'retroarch.default.cfg'
        if (Test-Path -LiteralPath $default) { Copy-Item -LiteralPath $default -Destination $cfg }
    }
    $force = [ordered]@{
        video_driver = 'glcore'; video_shader_enable = 'true'; auto_shaders_enable = 'true'; global_core_options = 'false'
        # Accidental changes in the in-game menu must not lower the quality permanently.
        config_save_on_exit = 'false'
        rgui_config_directory = (Get-CleanPath $dir 'config')
        system_directory = (Get-CleanPath $Root 'BIOS/RetroArch')
        video_fullscreen = 'true'; video_windowed_fullscreen = 'true'
        # Start+Select leaves the game, L3+R3 opens the menu.
        input_quit_gamepad_combo = '4'; quit_press_twice = 'false'; input_menu_toggle_gamepad_combo = '2'
    }
    foreach ($key in $force.Keys) { Set-IniValue $cfg '' $key $force[$key] -Quote }

    $shaders = Join-Path $dir 'shaders/retro-console/scalefx'
    New-Item -ItemType Directory -Force -Path $shaders | Out-Null
    Copy-Item -Path (Join-Path $ShaderSource '*') -Destination $shaders -Force
    foreach ($core in $script:SpriteCores) {
        $folder = Join-Path $dir "config/$core"
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $folder "$core.slangp"),
            "#reference `"../../shaders/retro-console/scalefx/scalefx-9x.slangp`"`n", $script:Utf8NoBom)
    }
    $opt = Join-Path $Root $script:N64Options
    Set-IniValue $opt '' 'mupen64plus-rdp-plugin' 'gliden64' -Quote
    Set-IniValue $opt '' 'mupen64plus-43screensize' $Quality.N64 -Quote
    Set-IniValue $opt '' 'mupen64plus-EnableNativeResFactor' '0' -Quote
}

function Set-PCSX2Config {
    param([string]$Root, [hashtable]$Quality)
    $dir = Join-Path $Root 'Emulators/PCSX2-Qt'
    $ini = Join-Path $dir 'inis/PCSX2.ini'
    New-Item -ItemType File -Force -Path (Join-Path $dir 'portable.ini') | Out-Null
    Set-IniValue $ini 'UI' 'SettingsVersion' '1'
    Set-IniValue $ini 'UI' 'SetupWizardIncomplete' 'false'
    Set-IniValue $ini 'UI' 'ConfirmShutdown' 'false' -OnlyIfMissing
    Set-IniValue $ini 'Folders' 'Bios' (Get-CleanPath $Root 'BIOS/PS2')
    Set-IniValue $ini 'GameList' 'RecursivePaths' (Get-CleanPath $Root 'ROMs/ps2') -OnlyIfMissing
    Set-IniValue $ini 'EmuCore/GS' 'upscale_multiplier' ([string]$Quality.PS2)
    Set-IniValue $ini 'EmuCore/Speedhacks' 'vuThread' 'true' -OnlyIfMissing
    # Patches from the PCSX2 team change the running game's code: real 16:9 and no interlacing flicker.
    Set-IniValue $ini 'EmuCore' 'EnableWideScreenPatches' 'true' -OnlyIfMissing
    Set-IniValue $ini 'EmuCore' 'EnableNoInterlacingPatches' 'true' -OnlyIfMissing
    Set-IniValue $ini 'InputSources' 'Keyboard' 'true' -OnlyIfMissing
    Set-IniValue $ini 'InputSources' 'SDL' 'true' -OnlyIfMissing
    Set-IniValue $ini 'Hotkeys' 'ShutdownVM' 'SDL-0/Back & SDL-0/Start' -OnlyIfMissing
    Set-IniValue $ini 'Hotkeys' 'OpenPauseMenu' 'Keyboard/Escape' -OnlyIfMissing
    Set-PadBindings $ini 'DualShock2' @{ South = 'FaceSouth'; East = 'FaceEast'; West = 'FaceWest'; North = 'FaceNorth' }
}

function Set-DuckStationConfig {
    param([string]$Root, [hashtable]$Quality)
    $dir = Join-Path $Root 'Emulators/duckstation'
    $ini = Join-Path $dir 'settings.ini'
    New-Item -ItemType File -Force -Path (Join-Path $dir 'portable.txt') | Out-Null
    Set-IniValue $ini 'Main' 'SettingsVersion' '3'
    Set-IniValue $ini 'Main' 'SetupWizardIncomplete' 'false'
    Set-IniValue $ini 'Main' 'ConfirmPowerOff' 'false' -OnlyIfMissing
    Set-IniValue $ini 'AutoUpdater' 'CheckAtStartup' 'false' -OnlyIfMissing
    Set-IniValue $ini 'BIOS' 'SearchDirectory' (Get-CleanPath $Root 'BIOS/PS1')
    Set-IniValue $ini 'GameList' 'RecursivePaths' (Get-CleanPath $Root 'ROMs/psx') -OnlyIfMissing
    Set-IniValue $ini 'GPU' 'ResolutionScale' ([string]$Quality.PS1)
    Set-IniValue $ini 'GPU' 'PGXPEnable' 'true' -OnlyIfMissing
    Set-IniValue $ini 'InputSources' 'Keyboard' 'true' -OnlyIfMissing
    Set-IniValue $ini 'InputSources' 'SDL' 'true' -OnlyIfMissing
    Set-IniValue $ini 'Hotkeys' 'PowerOff' 'SDL-0/Back & SDL-0/Start' -OnlyIfMissing
    Set-IniValue $ini 'Hotkeys' 'OpenPauseMenu' 'Keyboard/Escape' -OnlyIfMissing
    Set-PadBindings $ini 'AnalogController' @{ South = 'A'; East = 'B'; West = 'X'; North = 'Y' }
    foreach ($serial in $script:PS1NativeOnly) {
        $game = Join-Path $dir "gamesettings/$serial.ini"
        if (Test-Path -LiteralPath $game) { continue }
        Set-IniValue $game 'PostProcessing' 'Enabled' 'true'
        Set-IniValue $game 'PostProcessing' 'StageCount' '1'
        Set-IniValue $game 'PostProcessing/Stage1' 'ShaderName' 'dolphinfx/edge-smoothing/XBR'
    }
}

function Set-PPSSPPConfig {
    param([string]$Root, [hashtable]$Quality)
    $ini = Join-Path $Root 'Emulators/PPSSPP/memstick/PSP/SYSTEM/ppsspp.ini'
    Set-IniValue $ini 'General' 'FirstRun' 'False'
    Set-IniValue $ini 'General' 'CheckForNewVersion' 'False' -OnlyIfMissing
    Set-IniValue $ini 'Graphics' 'InternalResolution' ([string]$Quality.PSP)
    Set-IniValue $ini 'Graphics' 'GraphicsBackend' '3 (VULKAN)' -OnlyIfMissing
    Set-IniValue $ini 'Graphics' 'FullScreen' 'True' -OnlyIfMissing
}

function Set-FlycastConfig {
    param([string]$Root, [hashtable]$Quality)
    $cfg = Join-Path $Root 'Emulators/flycast/emu.cfg'
    Set-IniValue $cfg 'config' 'rend.Resolution' ([string]$Quality.Dreamcast)
    Set-IniValue $cfg 'config' 'pvr.rend' '4' -OnlyIfMissing
    Set-IniValue $cfg 'config' 'UploadCrashLogs' 'no' -OnlyIfMissing
    Set-IniValue $cfg 'config' 'Dreamcast.ContentPath' (Get-CleanPath $Root 'ROMs/dreamcast') -OnlyIfMissing
    Set-IniValue $cfg 'window' 'fullscreen' 'yes' -OnlyIfMissing
}

function Set-DolphinConfig {
    param([string]$Root, [hashtable]$Quality)
    $dir = Join-Path $Root 'Emulators/Dolphin-x64'
    New-Item -ItemType File -Force -Path (Join-Path $dir 'portable.txt') | Out-Null
    $user = Join-Path $dir 'User/Config'
    Set-IniValue (Join-Path $user 'GFX.ini') 'Settings' 'InternalResolution' ([string]$Quality.GameCube)
    $main = Join-Path $user 'Dolphin.ini'
    Set-IniValue $main 'Display' 'Fullscreen' 'True' -OnlyIfMissing
    Set-IniValue $main 'Interface' 'ConfirmStop' 'False' -OnlyIfMissing
    Set-IniValue $main 'Analytics' 'PermissionAsked' 'True' -OnlyIfMissing
    Set-IniValue $main 'Analytics' 'Enabled' 'False' -OnlyIfMissing
    $pads = Join-Path $user 'GCPadNew.ini'
    if (-not (Test-Path -LiteralPath $pads)) {
        $map = [ordered]@{
            'Buttons/A' = '`Button A`'; 'Buttons/B' = '`Button B`'; 'Buttons/X' = '`Button X`'; 'Buttons/Y' = '`Button Y`'
            'Buttons/Z' = '`Shoulder R`'; 'Buttons/Start' = '`Start`'
            'Main Stick/Up' = '`Left Y+`'; 'Main Stick/Down' = '`Left Y-`'; 'Main Stick/Left' = '`Left X-`'; 'Main Stick/Right' = '`Left X+`'
            'C-Stick/Up' = '`Right Y+`'; 'C-Stick/Down' = '`Right Y-`'; 'C-Stick/Left' = '`Right X-`'; 'C-Stick/Right' = '`Right X+`'
            'Triggers/L' = '`Trigger L`'; 'Triggers/R' = '`Trigger R`'; 'Triggers/L-Analog' = '`Trigger L`'; 'Triggers/R-Analog' = '`Trigger R`'
            'D-Pad/Up' = '`Pad N`'; 'D-Pad/Down' = '`Pad S`'; 'D-Pad/Left' = '`Pad W`'; 'D-Pad/Right' = '`Pad E`'
            'Rumble/Motor' = '`Motor L` | `Motor R`'
        }
        foreach ($n in 1, 2) {
            Set-IniValue $pads "GCPad$n" 'Device' "XInput/$($n - 1)/Gamepad"
            foreach ($key in $map.Keys) { Set-IniValue $pads "GCPad$n" $key $map[$key] }
        }
        Set-IniValue $main 'Core' 'SIDevice0' '6' -OnlyIfMissing
        Set-IniValue $main 'Core' 'SIDevice1' '6' -OnlyIfMissing
    }
    $keys = Join-Path $user 'Hotkeys.ini'
    if (-not (Test-Path -LiteralPath $keys)) {
        Set-IniValue $keys 'Hotkeys' 'Device' 'XInput/0/Gamepad'
        Set-IniValue $keys 'Hotkeys' 'General/Stop' '`Back` & `Start`'
    }
}

function Set-MenuConfig {
    param([string]$Root, [string]$SystemsFile)
    $data = Join-Path $Root 'ES-DE/ES-DE'
    $systems = Join-Path $data 'custom_systems'
    New-Item -ItemType Directory -Force -Path $systems | Out-Null
    Copy-Item -LiteralPath $SystemsFile -Destination (Join-Path $systems 'es_systems.xml') -Force
    New-Item -ItemType File -Force -Path (Join-Path $Root 'ES-DE/portable.txt') | Out-Null
    $settings = Join-Path $data 'settings/es_settings.xml'
    $line = '<string name="ROMDirectory" value="%ESPATH%\..\ROMs" />'
    if (-not (Test-Path -LiteralPath $settings)) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $settings) | Out-Null
        [System.IO.File]::WriteAllText($settings, "<?xml version=`"1.0`"?>`n$line`n", $script:Utf8NoBom)
        return
    }
    $text = [System.IO.File]::ReadAllText($settings)
    if ($text -match '<string name="ROMDirectory" value="[^"]*"\s*/>') {
        $text = $text.Replace($Matches[0], $line)
    }
    else { $text = $text.TrimEnd() + "`n$line`n" }
    [System.IO.File]::WriteAllText($settings, $text, $script:Utf8NoBom)
}

function Set-AllConfigs {
    param([string]$Root, [hashtable]$Quality, [string]$InstallerDir)
    Set-RetroArchConfig $Root $Quality (Join-Path $InstallerDir 'shaders/scalefx')
    Set-PCSX2Config $Root $Quality
    Set-DuckStationConfig $Root $Quality
    Set-PPSSPPConfig $Root $Quality
    Set-FlycastConfig $Root $Quality
    Set-DolphinConfig $Root $Quality
    Set-MenuConfig $Root (Join-Path $InstallerDir 'es_systems.xml')
}

# ----------------------------------------------------------------- HD floor --

function Get-HdChecks {
    # One entry per setting that decides the picture height. Native = lines the console itself draws.
    param([string]$Root)
    $floor = Get-QualityProfile 'HD'
    $e = Join-Path $Root 'Emulators'
    $checks = New-Object System.Collections.ArrayList
    function Add($Title, $Path, $Section, $Key, $Floor, $Native, $Quoted) {
        [void]$checks.Add([pscustomobject]@{ Title = $Title; Path = $Path; Section = $Section; Key = $Key; Floor = [string]$Floor; Native = $Native; Quoted = $Quoted })
    }
    $ps2 = Join-Path $e 'PCSX2-Qt'; $ps1 = Join-Path $e 'duckstation'; $psp = Join-Path $e 'PPSSPP/memstick/PSP/SYSTEM'
    Add 'PlayStation 2' (Join-Path $ps2 'inis/PCSX2.ini') 'EmuCore/GS' 'upscale_multiplier' $floor.PS2 448 $false
    Add 'PlayStation 1' (Join-Path $ps1 'settings.ini') 'GPU' 'ResolutionScale' $floor.PS1 240 $false
    Add 'PSP' (Join-Path $psp 'ppsspp.ini') 'Graphics' 'InternalResolution' $floor.PSP 272 $false
    Add 'Dreamcast' (Join-Path $e 'flycast/emu.cfg') 'config' 'rend.Resolution' $floor.Dreamcast 1 $false
    Add 'Nintendo 64' (Join-Path $Root $script:N64Options) '' 'mupen64plus-43screensize' $floor.N64 1 $true
    Add 'GameCube / Wii' (Join-Path $e 'Dolphin-x64/User/Config/GFX.ini') 'Settings' 'InternalResolution' $floor.GameCube 480 $false
    # Per-game settings can lower the resolution too.
    $perGame = @(
        @('PS2, настройки игры', (Join-Path $ps2 'gamesettings'), '*.ini', 'EmuCore/GS', 'upscale_multiplier', $floor.PS2, 448),
        @('PS1, настройки игры', (Join-Path $ps1 'gamesettings'), '*.ini', 'GPU', 'ResolutionScale', $floor.PS1, 240),
        @('PSP, настройки игры', $psp, '*_ppsspp.ini', 'Graphics', 'InternalResolution', $floor.PSP, 272),
        @('GameCube / Wii, настройки игры', (Join-Path $e 'Dolphin-x64/User/GameSettings'), '*.ini', 'Video_Settings', 'InternalResolution', $floor.GameCube, 480))
    foreach ($g in $perGame) {
        if (-not (Test-Path -LiteralPath $g[1])) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $g[1] -Filter $g[2] -File)) {
            if ($null -ne (Get-IniValue $file.FullName $g[3] $g[4])) {
                Add "$($g[0]) $($file.BaseName)" $file.FullName $g[3] $g[4] $g[5] $g[6] $false
            }
        }
    }
    return , $checks
}

function Get-PictureLines {
    param([string]$Value, [int]$Native)
    $number = 0.0
    $text = $Value
    if ($text -match '^\d+x(\d+)$') { $text = $Matches[1] }
    $style = [System.Globalization.NumberStyles]::Float
    if (-not [double]::TryParse($text, $style, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { return 0 }
    return [int][math]::Floor($number * $Native)
}

function Test-HdQuality {
    # Reports every system; with -Fix raises anything below 720 lines back to the HD floor.
    param([string]$Root, [switch]$Fix)
    foreach ($c in (Get-HdChecks $Root)) {
        $value = Get-IniValue $c.Path $c.Section $c.Key
        $lines = 0
        if ($null -ne $value) { $lines = Get-PictureLines $value $c.Native }
        $fixed = $false
        if ($lines -lt 720 -and $Fix) {
            Set-IniValue $c.Path $c.Section $c.Key $c.Floor -Quote:$c.Quoted
            $lines = Get-PictureLines (Get-IniValue $c.Path $c.Section $c.Key) $c.Native
            $fixed = $true
        }
        [pscustomobject]@{ System = $c.Title; Lines = $lines; Ok = ($lines -ge 720); Fixed = $fixed }
    }
    # 2D consoles: the 9x sprite filter must be on for every core. Game Boy has the smallest screen: 144 x 9 = 1296.
    $cfg = Join-Path $Root $script:RetroArchCfg
    $names = @{ 'Mesen' = @('Денди', 240); 'Snes9x' = @('Super Nintendo', 224); 'Genesis Plus GX' = @('Sega', 192); 'Gambatte' = @('Game Boy', 144); 'mGBA' = @('Game Boy Advance', 160) }
    $fixedCfg = $false
    foreach ($pair in @(@('video_shader_enable', 'true'), @('auto_shaders_enable', 'true'), @('video_driver', 'glcore'))) {
        if ((Get-IniValue $cfg '' $pair[0]) -ne $pair[1] -and $Fix) { Set-IniValue $cfg '' $pair[0] $pair[1] -Quote; $fixedCfg = $true }
    }
    $filterOn = ((Get-IniValue $cfg '' 'video_shader_enable') -eq 'true') -and ((Get-IniValue $cfg '' 'auto_shaders_enable') -eq 'true') -and
        ((Get-IniValue $cfg '' 'video_driver') -eq 'glcore') -and
        (Test-Path -LiteralPath (Join-Path $Root 'Emulators/RetroArch-Win64/shaders/retro-console/scalefx/scalefx-9x.slangp'))
    foreach ($core in $script:SpriteCores) {
        $preset = Join-Path $Root "Emulators/RetroArch-Win64/config/$core/$core.slangp"
        $on = $filterOn -and (Test-Path -LiteralPath $preset) -and ([System.IO.File]::ReadAllText($preset) -match 'scalefx-9x')
        $lines = $names[$core][1]
        if ($on) { $lines = $lines * 9 }
        [pscustomobject]@{ System = $names[$core][0]; Lines = $lines; Ok = ($lines -ge 720); Fixed = ($fixedCfg -and $on) }
    }
}

Export-ModuleMember -Function Get-IniValue, Set-IniValue, Get-QualityProfile, Select-Quality, Save-Url, Save-Package,
    Test-FileHash, Expand-Package, Set-AllConfigs, Test-HdQuality, Get-PictureLines, Get-CleanPath
