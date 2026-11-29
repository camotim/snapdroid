# Snap Droid

Scaffolding to boot the **Android 17 GSI** bare metal on a **Samsung Galaxy Book4 Edge**
(Snapdragon X, Windows 11 ARM64), using the **Anatase** kernel, **rEFInd**, and `.img`
files kept on an **exFAT** partition. A GitHub Actions workflow builds everything into
release zips; `install.ps1` installs them from Windows.

> **Status: untested scaffolding.** Nothing here has been booted to the Android UI.
> What *was* checked: the GSI unpacks, grows and unshares correctly (tested on the real
> image), `vendor.img` builds, all scripts and the workflow parse. What was *not*:
> the kernel build in CI, the initrd on hardware, `install.ps1` on Windows (no PowerShell
> was available), and Android's first-stage init accepting this layout.
> Read "Known unknowns" before you run anything on your only laptop.

## Target hardware (what the research found)

Samsung Galaxy Book4 Edge 15.6": **NP750XQB**, Snapdragon X Plus **X1P42100** (Windows
reports it as X126100), 16 GB, **eUFS 4.0 storage (no NVMe)**, Elan touchpad. Sources:
`ciscobugger/book4-edge-linux`, Omarchy discussion #15860 and omarchy-pkgs #2303/#3240, and the
Anatase `patchwork` tree.

- **Boot with `efi=noruntime`**: no EFI variable runtime services; the kernel hangs early
  without it. `config/cmdline.txt` has it with `clk_ignore_unused pd_ignore_unused`.
- **Boot path is free.** Your firmware boots entries from any path (ciscobugger's note that his
  must live at `\EFI\Microsoft\Boot\bootmgfw.efi` does not apply), so the installer just adds a
  firmware entry for rEFInd. Reorder it in the firmware menu; keep Windows Boot Manager second as a
  fail-safe. `-SeparateEsp` puts the boot files on their own FAT32 volume labelled `ANDROID_ESP`
  instead of the Windows EFI partition, so Windows servicing never touches them.
- **No touchscreen on this model.** Input is keyboard + touchpad only; the vendor image declares
  `faketouch`. Android's input stack classifies by evdev capabilities, so no touchpad IDC is needed.
- **Anatase's 15" tree already has your Elan touchpad** (`touchpad@15`, `hid-descr-addr = <0x1>`;
  the same values as omarchy-pkgs #3240) and the EmuEC Type-C/charger driver
  (`CONFIG_TYPEC_SAMSUNG_EMUEC=m`), so neither needs patching here.
- **Samsung-signed firmware** is loaded from `qcom/x1p42100/SAMSUNG/NP750XQB/` on every 15" unit:
  `qcadsp8380.mbn`, `adsp_dtbs.elf`, `qccdsp8380.mbn`, `cdsp_dtbs.elf`, `qcdxkmsucpurwa.mbn`
  (GPU zap), `qcvss8380.mbn` (video). Without them: no GPU, audio or battery state.
- **Known upstream problems** (not fixable here): s2idle resume is intermittent (UFS PHY
  timeout on suspend entry), Bluetooth HFP crashes the WCN7850, no fingerprint reader in the
  DT, USB-C dock video/charging only if attached at boot, no working RTC (stale clock until
  NTP), Wi-Fi needs a board file built locally (`scripts/make-board-2.sh` in ciscobugger's
  repo; its licence forbids shipping it).

## How it fits together

```
Windows disk
 ├─ ESP (FAT32)   \EFI\refind\...        rEFInd (aarch64) + refind.conf stanza
 │                \EFI\android\          vmlinuz.efi  book4edge.dtb  initrd.img
 ├─ C:            Windows (shrunk to make room)
 └─ ANDROID (exFAT)  \android\           system.img  vendor.img  ramdisk.img  userdata.img
```

Boot: firmware → rEFInd → Anatase kernel (EFI stub loads the DTB via `dtb=`) → initrd →
the initrd loads modules, finds the exFAT partition, loop-mounts the images
(`loop0` system, `loop1` vendor, `loop2` userdata), overlays `ramdisk.img` on the system
image, and `switch_root`s into Android's `init`.

## Repo layout

| Path | Purpose |
|---|---|
| `install.ps1` | Windows installer: partition, copy images, rEFInd, firmware boot entry (`-Uninstall` reverts) |
| `.github/workflows/build.yml` | Builds kernel (Fedora container, arm64 runner), images, initrd; publishes the release |
| `config/build.env` | GSI URL, DTB name, sizes, versions |
| `config/fstab.book4edge`, `config/cmdline.txt` | fstab baked into vendor/ramdisk; kernel cmdline |
| `scripts/build-kernel.sh` | Anatase kernel with plain kbuild in a Fedora container (submodules, `config/anatase.config` + Android overrides, sanity checks) → `vmlinuz.efi`, DTB, modules |
| `scripts/build-android.sh` | GSI → patched `system.img`, plus `vendor.img` and `ramdisk.img` |
| `scripts/build-initrd.sh`, `initrd/init` | busybox initrd that mounts the images |
| `scripts/collect-from-anatase.sh` | Run on your working Anatase install: cmdline, module list, firmware |
| `scripts/check-android-config.sh` | Reports missing Android-relevant kernel options |
| `vendor/`, `ramdisk/` | Contents of `vendor.img` / `ramdisk.img` |
| `qemu/` | Generic QEMU/KVM/TCG test target: disk builder, runner, smoke test |
| `modules/initrd.list`, `firmware/` | Modules and firmware placed in the initrd |

## Setup

1. The installer defaults to `-Repo camotim/snapdroid`.
2. **On your working Anatase install**, from the repo root:
   `sudo scripts/collect-from-anatase.sh`, then commit `config/` and `firmware/`. It writes
   `modules/lsmod-anatase.txt` as a reference: compare it with `modules/storage.list` and
   `modules/late.list` (which already carry the known-good Book4 Edge set) and add anything
   your machine loads that they lack. Only redistributable linux-firmware files are collected;
   Samsung-signed ones are skipped (see "Firmware and licensing").
3. **Commit `config/anatase.config`** (collect-from-anatase.sh writes it from `/proc/config.gz`): the
   CI kernel build uses exactly the config that boots your laptop, then appends
   `kernel/config-overrides/*.config` (Android needs C binder, legacy iptables, F2FS). Without it
   the build falls back to merging the Fedora fragments and **refuses to continue** if UFS, the MSM
   GPU, the remoteproc driver, exFAT or binder are missing. Check what is still missing with
   `scripts/check-android-config.sh config/anatase.config`.
4. Tag and push: `git tag v0.1.0 && git push --tags`. The workflow runs
   (the kernel job can take a few hours) and publishes:
   `install.ps1`, `android-book4edge-payload.zip`, `android-book4edge-system.zip.001…`.
5. On Windows, in an **elevated** PowerShell:
   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   irm https://github.com/camotim/snapdroid/releases/latest/download/install.ps1 -OutFile install.ps1
   .\install.ps1            # shrinks C: by 24 GB; use -PartitionSizeGB or -UseExistingPartition
   ```
   Disable Secure Boot, have your BitLocker key ready, and back up first. Boot via the
   firmware menu entry "rEFInd (Android)" (F10 on Samsung). To keep the boot files off the Windows
   EFI partition, create a FAT32 volume labelled `ANDROID_ESP` first and run with `-SeparateEsp` (the
   script prints the commands if it is missing). Remove everything with
   `.\install.ps1 -Uninstall`.

## Firmware and licensing

The DSP/GPU/video blobs are signed by Samsung/Qualcomm for this board and are **not
redistributable**, so the release contains none of them. `install.ps1` copies them from your own
Windows DriverStore (SHA-256 checked against the values verified by ciscobugger and
omarchy-pkgs) into `<ANDROID drive>:\android\firmware\qcom\x1p42100\SAMSUNG\NP750XQB`.
The initrd loads them from there before starting the DSPs and the GPU driver. If Windows lacks
them, rerun with `-DownloadFirmware` (fetches Samsung's pinned driver pack) or place them
yourself and use `-SkipFirmware`. The repo and releases can therefore stay public.
Redistributable linux-firmware files collected by `scripts/collect-from-anatase.sh` go in
`firmware/` and into `initrd.img`.

## Testing without the laptop (QEMU)

`qemu/` boots the same images and initrd on a generic aarch64 QEMU machine with the Snapdragon-only
parts switched off (`androidimg.qemu=1`), which is the cheapest way to find out whether Android's
first-stage init accepts this layout. CI runs it as the `qemu-smoke` job (always TCG: GitHub
runners have no KVM); locally see `qemu/README.md`.

## Known unknowns (where I expect the first failures)

- **Android's first-stage init vs. pre-mounted images.** The initrd mounts system, vendor and
  userdata itself and `fstab.book4edge` points at `/dev/block/loop{1,2}`. Whether Android 17's
  init accepts that, and which fstab path it reads, must be checked against
  `system/core/init/first_stage_mount.cpp` for this release. Boot with
  `androidboot.first_stage_console=1` and watch the log.
- **`vendor.img` is a skeleton.** No HAL binaries are included. Android needs at least the
  graphics allocator/composer and health HALs declared in `vendor/etc/vintf/manifest.xml`,
  built from AOSP (Mesa freedreno/turnip, minigbm, drm_hwcomposer). Expect `surfaceflinger`
  to fail until then.
- **Kernel config.** Rust binder is enabled in the Anatase config; verify Android userspace
  works against it. The checker lists other missing options.
- **Initrd module lists** are ciscobugger's known-good set plus our filesystems and the EmuEC
  driver, not yet run through this initrd; compare with `modules/lsmod-anatase.txt` (Setup step 2).
- **No 32-bit.** Oryon cores are AArch64-only, so `ro.zygote=zygote64`.
- **`dtb=` loading.** The EFI stub supports it (`CONFIG_EFI_ARMSTUB_DTB_LOADER=y` in the
  Anatase config); if rEFInd/firmware does not pass it through, switch to GRUB or systemd-boot
  with a `devicetree` line.
- **exFAT has no journal.** Shut Android down cleanly; keep Windows from mounting the
  partition while Android runs. Backups of `userdata.img` are cheap (it's one file).
- **Security.** The image is patched to `ro.debuggable=1`, `ro.secure=0`, and boots with
  SELinux permissive and adb auth off. Bring-up only.
- **GitHub limits.** Release assets are capped at 2 GB each, hence the split system zip;
  arm64 runners have limited disk, so the kernel job frees space first and may still be tight.
