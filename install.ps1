#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Installs the bare-metal Android 17 setup for the Galaxy Book4 Edge (Windows 11 ARM64).

.DESCRIPTION
  1. Finds (or creates by shrinking C:) an exFAT partition labelled ANDROID.
  2. Copies system.img, vendor.img, ramdisk.img, userdata.img to <drive>:\android\.
  3. Copies kernel, DTB, initrd and rEFInd to the EFI System Partition.
  4. Adds a rEFInd boot entry to the firmware boot menu (Windows is untouched).
     With -SeparateEsp the boot files go to your own FAT32 volume labelled ANDROID_ESP
     instead of the Windows EFI partition, so Windows servicing never touches them.

  Run from the extracted payload zip, or standalone: it downloads what it needs
  from the GitHub release.

.EXAMPLE
  .\install.ps1
.EXAMPLE
  .\install.ps1 -PartitionSizeGB 32 -MakeDefault
.EXAMPLE
  .\install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [string]$Repo = 'camotim/snapdroid',
    [string]$Tag = 'latest',
    [string]$WorkDir = (Join-Path $env:TEMP 'android-book4edge'),
    [string]$PayloadDir,
    [int]$PartitionSizeGB = 24,
    [string]$PartitionLabel = 'ANDROID',
    [switch]$UseExistingPartition,
    [switch]$MakeDefault,
    [switch]$SeparateEsp,
    [string]$EspLabel = 'ANDROID_ESP',
    [switch]$SkipFirmware,
    [switch]$DownloadFirmware,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$BcdDescription = 'rEFInd (Android)'
$EspGptType = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
$MarkerBegin = '# >>> android-book4edge >>>'
$MarkerEnd = '# <<< android-book4edge <<<'

function Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "!!  $m" -ForegroundColor Yellow }
function Confirm-Yes($prompt) {
    $a = Read-Host "$prompt`nType YES (capitals) to continue"
    if ($a -cne 'YES') { throw 'Aborted by user.' }
}
function Get-FreeLetter {
    foreach ($l in 'S', 'T', 'U', 'V', 'W', 'Y', 'Z') {
        if (-not (Test-Path "${l}:\")) { return $l }
    }
    throw 'No free drive letter for the EFI System Partition.'
}

function Mount-Esp {
    $disk = (Get-Partition -DriveLetter C).DiskNumber
    $esp = Get-Partition -DiskNumber $disk | Where-Object { $_.GptType -eq $EspGptType } | Select-Object -First 1
    if (-not $esp) { throw 'EFI System Partition not found on the Windows disk.' }
    if ($esp.DriveLetter) { return @{ Letter = [string]$esp.DriveLetter; Added = $false } }
    $l = Get-FreeLetter
    & mountvol.exe "${l}:" /S
    if ($LASTEXITCODE -ne 0) { throw "mountvol /S failed ($LASTEXITCODE)." }
    return @{ Letter = $l; Added = $true }
}
function Mount-SeparateEsp {
    $v = Get-Volume | Where-Object { $_.FileSystemLabel -eq $EspLabel -and $_.FileSystem -eq 'FAT32' } | Select-Object -First 1
    if (-not $v) {
        throw @"
No FAT32 volume labelled '$EspLabel' found. Create a small one first (elevated PowerShell),
after freeing space on the disk, for example:

  `$p = New-Partition -DiskNumber <n> -Size 512MB -GptType '$EspGptType'
  Format-Volume -Partition `$p -FileSystem FAT32 -NewFileSystemLabel $EspLabel

then rerun with -SeparateEsp. Afterwards put it first in the firmware boot order and keep
Windows Boot Manager second.
"@
    }
    if ($v.DriveLetter) { return @{ Letter = [string]$v.DriveLetter; Added = $false } }
    $part = Get-Partition | Where-Object { $_.AccessPaths -contains $v.Path } | Select-Object -First 1
    if (-not $part) { throw "Could not find the partition behind the '$EspLabel' volume." }
    $l = Get-FreeLetter
    Add-PartitionAccessPath -InputObject $part -AccessPath "${l}:\"
    return @{ Letter = $l; Added = $true; Part = $part }
}
function Get-TargetEsp {
    if ($SeparateEsp) { return Mount-SeparateEsp }
    return Mount-Esp
}
function Dismount-Esp($e) {
    if (-not $e.Added) { return }
    if ($e.Part) { Remove-PartitionAccessPath -InputObject $e.Part -AccessPath "$($e.Letter):\" }
    else { & mountvol.exe "$($e.Letter):" /D | Out-Null }
}

function Get-BcdEntries {
    $text = (& bcdedit.exe /enum firmware) -join "`n"
    $found = @()
    foreach ($block in ($text -split "(?m)^\s*$")) {
        if ($block -match [regex]::Escape($BcdDescription) -and $block -match '(\{[0-9a-fA-F-]{36}\})') {
            $found += $Matches[1]
        }
    }
    return $found
}

# ---------------------------------------------------------------- uninstall
if ($Uninstall) {
    Step 'Removing the boot entry'
    foreach ($g in Get-BcdEntries) { & bcdedit.exe /delete $g | Out-Null; Write-Host "    deleted $g" }
    $esp = Get-TargetEsp
    try {
        $root = "$($esp.Letter):\EFI"
        if (Test-Path "$root\android") { Remove-Item "$root\android" -Recurse -Force; Write-Host '    removed \EFI\android' }
        $conf = "$root\refind\refind.conf"
        if (Test-Path "$root\refind\android-book4edge.installed") {
            Remove-Item "$root\refind" -Recurse -Force; Write-Host '    removed \EFI\refind'
        }
    } finally { Dismount-Esp $esp }
    $v = Get-Volume | Where-Object { $_.FileSystemLabel -eq $PartitionLabel -and $_.DriveLetter } | Select-Object -First 1
    if ($v -and (Test-Path "$($v.DriveLetter):\android")) {
        Confirm-Yes "Delete $($v.DriveLetter):\android (the Android images and all Android user data)?"
        Remove-Item "$($v.DriveLetter):\android" -Recurse -Force
    }
    Write-Host 'Done. The ANDROID partition itself was left in place; remove it in Disk Management and extend C: if you want the space back.'
    return
}

# ------------------------------------------------------------- pre-flight
Step 'Pre-flight checks'
if ((Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture -ne 12) {
    throw 'This installer is for Windows on Arm (ARM64) devices.'
}
try { if (Confirm-SecureBootUEFI) { Warn 'Secure Boot is ON: unsigned rEFInd/kernel will not boot. Turn it off in the firmware setup.' } } catch { }
try {
    $bl = Get-BitLockerVolume -MountPoint 'C:' -ErrorAction Stop
    if ($bl.ProtectionStatus -eq 'On') {
        Warn 'BitLocker is ON for C:. Changing boot entries / the EFI partition can trigger a recovery-key prompt. Have your key ready.'
    }
} catch { }
Warn 'This changes your disk layout and boot menu. Back up important data first.'

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

# --------------------------------------------------------------- get files
function Get-ReleaseAssets {
    $uri = if ($Tag -eq 'latest') { "https://api.github.com/repos/$Repo/releases/latest" }
           else { "https://api.github.com/repos/$Repo/releases/tags/$Tag" }
    (Invoke-RestMethod -Uri $uri -Headers @{ 'User-Agent' = 'android-book4edge-installer' }).assets
}
function Save-Asset($asset, $dest) {
    Write-Host ("    {0} ({1} MB)" -f $asset.name, [math]::Round($asset.size / 1MB))
    & curl.exe -L --fail --retry 3 -C - -o $dest $asset.browser_download_url
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $($asset.name)" }
}

$assets = $null
if (-not $PayloadDir) {
    if (Test-Path (Join-Path $PSScriptRoot 'payload\SHA256SUMS')) {
        $PayloadDir = Join-Path $PSScriptRoot 'payload'
    } else {
        Step "Downloading payload from github.com/$Repo ($Tag)"
        $assets = Get-ReleaseAssets
        $a = $assets | Where-Object { $_.name -eq 'android-book4edge-payload.zip' }
        if (-not $a) { throw 'android-book4edge-payload.zip not found in the release.' }
        $zip = Join-Path $WorkDir $a.name
        Save-Asset $a $zip
        & tar.exe -xf $zip -C $WorkDir
        $PayloadDir = Join-Path $WorkDir 'payload'
    }
}
foreach ($f in 'vmlinuz.efi', 'book4edge.dtb', 'initrd.img', 'vendor.img', 'ramdisk.img', 'cmdline.txt', 'SHA256SUMS') {
    if (-not (Test-Path (Join-Path $PayloadDir $f))) { throw "Payload is incomplete: $f missing in $PayloadDir" }
}

# system.img + userdata.img travel in a split zip (GitHub asset limit is 2 GB)
$sysParts = @()
foreach ($d in @($PSScriptRoot, (Split-Path $PayloadDir -Parent), $WorkDir)) {
    if ($d -and (Test-Path $d)) {
        $sysParts = @(Get-ChildItem -Path $d -Filter 'android-book4edge-system.zip.*' -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($sysParts.Count) { break }
    }
}
if (-not $sysParts.Count) {
    Step 'Downloading system image parts'
    if (-not $assets) { $assets = Get-ReleaseAssets }
    foreach ($a in ($assets | Where-Object { $_.name -like 'android-book4edge-system.zip.*' } | Sort-Object name)) {
        Save-Asset $a (Join-Path $WorkDir $a.name)
    }
    $sysParts = @(Get-ChildItem -Path $WorkDir -Filter 'android-book4edge-system.zip.*' | Sort-Object Name)
}
if (-not $sysParts.Count) { throw 'No android-book4edge-system.zip.* parts found.' }

# ------------------------------------------- Samsung-signed firmware (Windows)
# The audio/compute DSP, GPU zap shader and video blobs are signed by Samsung/Qualcomm for this
# board and are not redistributable, so they never travel in the release. They are copied from
# THIS PC's Windows DriverStore (or, with -DownloadFirmware, from Samsung's own driver pack) to
# <drive>:\android\firmware, where the initrd picks them up. Anatase's 15" device tree loads
# them from qcom/x1p42100/SAMSUNG/NP750XQB/ on every unit, including NP750XQA ones.
$FirmwareSubdir = 'firmware\qcom\x1p42100\SAMSUNG\NP750XQB'
$SamsungPackUrl = 'https://downloadcenter.samsung.com/content/DR/202507/20250721081640119/BASW-A4325A01_1063.zip'
$SamsungPackSha256 = '04b1d92deacf4ff7848224c7f3d5061618678d19c585ccb47786e672a719a843'
$FirmwareRequired = @('qcadsp8380.mbn', 'qccdsp8380.mbn', 'qcdxkmsucpurwa.mbn', 'adsp_dtbs.elf', 'cdsp_dtbs.elf')
$FirmwareOptional = @('qcvss8380.mbn', 'qcvss8380_pa.mbn', 'adspr.jsn', 'adsps.jsn', 'adspua.jsn', 'cdspr.jsn', 'battmgr.jsn')
# SHA-256 values these files were verified with (2025 pack: omacom/omarchy-pkgs
# samsung-galaxy-book4-edge-15-firmware; 2024 pack: ciscobugger/book4-edge-linux).
$FirmwareKnown = @{
    'qcadsp8380.mbn'     = @('d9477c06da25b770d88ebd04a2d46416a5ecd7bd56576e9df65e544f99715ff0', 'b38997ed85148c2431cddf779b03589091be20cc94f2ed832b8bd6f39f466f1a')
    'qccdsp8380.mbn'     = @('3095d8864934238f4d31d5a6a097c97fbf9fe61638a7ad374c97654318381bbd', '4a67a03367f2eff2f8a0e867ca25d2bf2fcd5aee3e41e2c9f436c804e257c789')
    'qcdxkmsucpurwa.mbn' = @('b2823a89d077bcd78150d06e97cc5ab61cfbbbb3c9577111ad589509acc8bca6', 'dbab90d2ce98dc49e57e3a7f72dd4847d11297642381b2e030f30f7701d954b2')
    'adsp_dtbs.elf'      = @('4384c2debe4fa3c4075df433642405cfc76123dc1d1d2b32274a6ebec45765bb', 'e5749363f0058c94f7efe46a4b0aed9d5d9541398870de979cd9a92b820347f9')
    'cdsp_dtbs.elf'      = @('2a5584ca2fc7d476407d045f38335730c54297fe1d37097356d6c7e5270063f2', '93941f040da14b8305d39579686d886706d22954a538b03da676c1aaa191797f')
    'qcvss8380_pa.mbn'   = @('64c6666df28ed53d40ea5a5f17950474aaf2120bebc5fc5c28c0b0ccb2c51349')
    'adspr.jsn'          = @('e9ba7199626b0c03f2ec02822d744f678ad567fe0625a28fe5f5908b7281e9db')
    'adsps.jsn'          = @('19b1396b5e2c0d14fb8a4eb8e47181df7f62989f4af519b439cf0ee45a46f76e')
    'adspua.jsn'         = @('d65dc1aedce2c1131da8ffaed7dcffc05cc9c58da491e0c39acb2ac5b3f4bc1d')
    'cdspr.jsn'          = @('7e46c515ab1bb012768be6e961eca69b1c8aad9af1cbac886b3b5ae8d4228f64')
}

function Find-FirmwareFiles([string]$Root, [string[]]$Names) {
    $found = @{}
    Get-ChildItem -Path $Root -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $Names -contains $_.Name } |
        ForEach-Object {
            if (-not $found.ContainsKey($_.Name)) { $found[$_.Name] = @() }
            $found[$_.Name] += $_
        }
    return $found
}

function Install-SamsungFirmware([string]$Dest) {
    Step 'Collecting Samsung-signed firmware from this Windows install'
    $all = $FirmwareRequired + $FirmwareOptional
    $found = Find-FirmwareFiles (Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository') $all
    $missing = @($FirmwareRequired | Where-Object { -not $found.ContainsKey($_) })
    if ($missing.Count -gt 0 -and $DownloadFirmware) {
        Step "Not in the DriverStore ($($missing -join ', ')); downloading Samsung's driver pack"
        $zip = Join-Path $WorkDir 'samsung-basw.zip'
        & curl.exe -L --fail --retry 3 -C - -o $zip $SamsungPackUrl
        if ($LASTEXITCODE -ne 0) { throw 'Downloading the Samsung driver pack failed.' }
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $SamsungPackSha256.ToUpper()) { throw 'Samsung driver pack checksum mismatch.' }
        $ex = Join-Path $WorkDir 'samsung-basw'
        New-Item -ItemType Directory -Force -Path $ex | Out-Null
        & tar.exe -xf $zip -C $ex
        $pack = Find-FirmwareFiles $ex $all
        foreach ($k in $pack.Keys) { $found[$k] = $pack[$k] }   # the pack's files win
    }
    $missing = @($FirmwareRequired | Where-Object { -not $found.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        throw "Firmware not found: $($missing -join ', '). Install Samsung's Qualcomm drivers in Windows first, or rerun with -DownloadFirmware (or -SkipFirmware to add it by hand)."
    }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    foreach ($name in $all) {
        if (-not $found.ContainsKey($name)) { Write-Host "    --  $name (not found, optional)"; continue }
        $cands = @($found[$name])
        $pick = $null
        foreach ($c in $cands) {
            $h = (Get-FileHash $c.FullName -Algorithm SHA256).Hash.ToLower()
            if ($FirmwareKnown.ContainsKey($name) -and ($FirmwareKnown[$name] -contains $h)) { $pick = $c; break }
        }
        if ($pick) { Write-Host "    ok  $name (verified)" }
        else {
            $pick = $cands | Sort-Object Length -Descending | Select-Object -First 1
            Warn "$name matches no verified hash (newer driver pack?); using the largest of $($cands.Count): $($pick.FullName)"
        }
        Copy-Item $pick.FullName (Join-Path $Dest $name) -Force
    }
}

# -------------------------------------------------------- exFAT partition
function Get-AndroidDrive {
    $v = Get-Volume | Where-Object { $_.FileSystemLabel -eq $PartitionLabel -and $_.FileSystem -eq 'exFAT' -and $_.DriveLetter } | Select-Object -First 1
    if ($v) { Step "Using existing exFAT volume $($v.DriveLetter): ($PartitionLabel)"; return [string]$v.DriveLetter }
    if ($UseExistingPartition) { throw "No exFAT volume labelled '$PartitionLabel' with a drive letter was found." }
    if ($PartitionSizeGB -lt 16) { throw 'PartitionSizeGB must be at least 16 (images need ~13 GB).' }
    $c = Get-Partition -DriveLetter C
    $sup = Get-PartitionSupportedSize -DriveLetter C
    $want = [int64]$PartitionSizeGB * 1GB
    $newSize = $c.Size - $want
    if ($newSize -lt $sup.SizeMin) {
        throw ("Cannot shrink C: by $PartitionSizeGB GB (max about {0} GB). Free up space / disable hibernation, or use a smaller size." -f [math]::Floor(($c.Size - $sup.SizeMin) / 1GB))
    }
    Confirm-Yes "This will shrink C: by $PartitionSizeGB GB and create an exFAT partition labelled '$PartitionLabel'."
    Step 'Shrinking C: and creating the partition'
    Resize-Partition -DriveLetter C -Size $newSize
    $p = New-Partition -DiskNumber $c.DiskNumber -Size ($want - 16MB) -AssignDriveLetter
    Format-Volume -Partition $p -FileSystem exFAT -NewFileSystemLabel $PartitionLabel -AllocationUnitSize 65536 -Confirm:$false | Out-Null
    return [string](Get-Partition -DiskNumber $c.DiskNumber -PartitionNumber $p.PartitionNumber).DriveLetter
}
$drive = Get-AndroidDrive
$dest = "${drive}:\android"
New-Item -ItemType Directory -Force -Path $dest | Out-Null

# ------------------------------------------------------------ copy images
Step "Extracting system.img and userdata.img to $dest (this takes a while)"
$joined = Join-Path $WorkDir 'system-joined.zip'
$out = [IO.File]::Create($joined)
try {
    foreach ($p in $sysParts) {
        $in = [IO.File]::OpenRead($p.FullName)
        try { $in.CopyTo($out, 4MB) } finally { $in.Dispose() }
    }
} finally { $out.Dispose() }
& tar.exe -xf $joined -C $dest
if ($LASTEXITCODE -ne 0) { throw 'Extracting the system image failed.' }
Remove-Item $joined -Force

Step 'Copying vendor.img and ramdisk.img'
Copy-Item (Join-Path $PayloadDir 'vendor.img') $dest -Force
Copy-Item (Join-Path $PayloadDir 'ramdisk.img') $dest -Force

if (-not $SkipFirmware) {
    Install-SamsungFirmware (Join-Path $dest $FirmwareSubdir)
} else {
    Warn "-SkipFirmware: put the firmware in $dest\$FirmwareSubdir yourself, or the GPU, audio and battery will not work."
}

Step 'Verifying checksums'
foreach ($line in Get-Content (Join-Path $PayloadDir 'SHA256SUMS')) {
    if ($line -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') { continue }
    $want = $Matches[1]; $name = $Matches[2]
    $path = if ($name -in 'system.img', 'userdata.img', 'vendor.img', 'ramdisk.img') { Join-Path $dest $name } else { Join-Path $PayloadDir $name }
    if (-not (Test-Path $path)) { throw "Missing file for checksum: $name" }
    $got = (Get-FileHash $path -Algorithm SHA256).Hash
    if ($got -ne $want.ToUpper()) { throw "Checksum mismatch: $name" }
    Write-Host "    ok  $name"
}

# ------------------------------------------------------- ESP + rEFInd + BCD
Step 'Installing boot files on the EFI System Partition'
$esp = Get-TargetEsp
try {
    $efi = "$($esp.Letter):\EFI"
    New-Item -ItemType Directory -Force -Path "$efi\android", "$efi\refind" | Out-Null
    Copy-Item (Join-Path $PayloadDir 'vmlinuz.efi')   "$efi\android\vmlinuz.efi"   -Force
    Copy-Item (Join-Path $PayloadDir 'book4edge.dtb') "$efi\android\book4edge.dtb" -Force
    Copy-Item (Join-Path $PayloadDir 'initrd.img')    "$efi\android\initrd.img"    -Force
    Copy-Item (Join-Path $PayloadDir 'refind\*') "$efi\refind" -Recurse -Force
    New-Item -ItemType File -Force -Path "$efi\refind\android-book4edge.installed" | Out-Null

    $conf = "$efi\refind\refind.conf"
    if (-not (Test-Path $conf)) { New-Item -ItemType File -Path $conf | Out-Null }
    $text = Get-Content $conf -Raw
    if ($null -eq $text) { $text = '' }
    $text = [regex]::Replace($text, "(?s)$([regex]::Escape($MarkerBegin)).*?$([regex]::Escape($MarkerEnd))\r?\n?", '')
    $cmdline = (Get-Content (Join-Path $PayloadDir 'cmdline.txt') -Raw).Trim()
    $opts = 'dtb=\EFI\android\book4edge.dtb androidboot.hardware=book4edge androidboot.selinux=permissive ' +
            'androidboot.first_stage_console=1 androidboot.verifiedbootstate=orange androidimg.dir=android ' +
            'console=tty0 loglevel=7 ' + $cmdline
    $stanza = @"
$MarkerBegin
menuentry "Android 17 (GSI, bare metal)" {
    loader  \EFI\android\vmlinuz.efi
    initrd  \EFI\android\initrd.img
    options "$opts"
}
$MarkerEnd
"@
    Set-Content -Path $conf -Value ($text.TrimEnd() + "`r`n`r`n" + $stanza + "`r`n") -Encoding ASCII

    # The firmware boot entry is created while the ESP is mounted: for -SeparateEsp the entry
    # must point at that partition (copying {bootmgr} would point at the Windows ESP).
    Step 'Adding a firmware boot entry for rEFInd'
    & bcdedit.exe /export (Join-Path $WorkDir 'bcd-backup') | Out-Null
    foreach ($g in Get-BcdEntries) { & bcdedit.exe /delete $g | Out-Null }
    $copyOut = (& bcdedit.exe /copy '{bootmgr}' /d $BcdDescription) -join ' '
    if ($copyOut -notmatch '(\{[0-9a-fA-F-]{36}\})') { throw "bcdedit /copy failed: $copyOut" }
    $guid = $Matches[1]
    if ($SeparateEsp) { & bcdedit.exe /set $guid device "partition=$($esp.Letter):" | Out-Null }
    & bcdedit.exe /set $guid path '\EFI\refind\refind_aa64.efi' | Out-Null
    if ($MakeDefault) { & bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addfirst | Out-Null }
    else              { & bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addlast  | Out-Null }
} finally { Dismount-Esp $esp }

Write-Host ''
Write-Host 'Installed.' -ForegroundColor Green
Write-Host "  Images:     $dest"
Write-Host "  Boot entry: $BcdDescription ($guid)" -NoNewline
Write-Host $(if ($MakeDefault) { ' (first in boot order)' } else { ' (added last; reorder it in the firmware boot menu / F10)' })
if ($SeparateEsp) { Write-Host "  Boot files: on the '$EspLabel' volume. Keep Windows Boot Manager second in the firmware boot order as a fail-safe." }
Write-Host '  BCD backup: ' (Join-Path $WorkDir 'bcd-backup')
Write-Host ('  Remove:     .\install.ps1 -Uninstall' + $(if ($SeparateEsp) { ' -SeparateEsp' } else { '' }))
Write-Host ''
Write-Host 'Nothing here has been verified to reach the Android UI yet. Expect to read the initrd/kernel log.' -ForegroundColor Yellow
