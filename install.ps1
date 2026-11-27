#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Installs the bare-metal Android 17 setup for the Galaxy Book4 Edge (Windows 11 ARM64).

.DESCRIPTION
  1. Finds (or creates by shrinking C:) an exFAT partition labelled ANDROID.
  2. Copies system.img, vendor.img, ramdisk.img, userdata.img to <drive>:\android\.
  3. Copies kernel, DTB, initrd and rEFInd to the EFI System Partition.
  4. Adds a rEFInd boot entry to the firmware boot menu (Windows is untouched).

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
    [string]$Repo = 'camotim/android-book4edge',
    [string]$Tag = 'latest',
    [string]$WorkDir = (Join-Path $env:TEMP 'android-book4edge'),
    [string]$PayloadDir,
    [int]$PartitionSizeGB = 24,
    [string]$PartitionLabel = 'ANDROID',
    [switch]$UseExistingPartition,
    [switch]$MakeDefault,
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
function Dismount-Esp($e) {
    if ($e.Added) { & mountvol.exe "$($e.Letter):" /D | Out-Null }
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
    $esp = Mount-Esp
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
$esp = Mount-Esp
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
} finally { Dismount-Esp $esp }

Step 'Adding a firmware boot entry for rEFInd'
& bcdedit.exe /export (Join-Path $WorkDir 'bcd-backup') | Out-Null
foreach ($g in Get-BcdEntries) { & bcdedit.exe /delete $g | Out-Null }
$copyOut = (& bcdedit.exe /copy '{bootmgr}' /d $BcdDescription) -join ' '
if ($copyOut -notmatch '(\{[0-9a-fA-F-]{36}\})') { throw "bcdedit /copy failed: $copyOut" }
$guid = $Matches[1]
& bcdedit.exe /set $guid path '\EFI\refind\refind_aa64.efi' | Out-Null
if ($MakeDefault) { & bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addfirst | Out-Null }
else              { & bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addlast  | Out-Null }

Write-Host ''
Write-Host 'Installed.' -ForegroundColor Green
Write-Host "  Images:     $dest"
Write-Host "  Boot entry: $BcdDescription ($guid)" -NoNewline
Write-Host $(if ($MakeDefault) { ' (first in boot order)' } else { ' (added last; pick it from the firmware boot menu, F10 on Samsung)' })
Write-Host '  BCD backup: ' (Join-Path $WorkDir 'bcd-backup')
Write-Host '  Remove:     .\install.ps1 -Uninstall'
Write-Host ''
Write-Host 'Nothing here has been verified to reach the Android UI yet. Expect to read the initrd/kernel log.' -ForegroundColor Yellow
