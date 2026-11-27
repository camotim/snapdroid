# android-book4edge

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
| `scripts/build-kernel.sh` | Anatase kernel as Fedora RPMs → `vmlinuz.efi`, DTB, modules |
| `scripts/build-android.sh` | GSI → patched `system.img`, plus `vendor.img` and `ramdisk.img` |
| `scripts/build-initrd.sh`, `initrd/init` | busybox initrd that mounts the images |
| `scripts/collect-from-anatase.sh` | Run on your working Anatase install: cmdline, module list, firmware |
| `scripts/check-android-config.sh` | Reports missing Android-relevant kernel options |
| `vendor/`, `ramdisk/` | Contents of `vendor.img` / `ramdisk.img` |
| `modules/initrd.list`, `firmware/` | Modules and firmware placed in the initrd |

## Setup

1. Create a GitHub repo (the installer defaults to `camotim/android-book4edge`; change
   `-Repo` or the default in `install.ps1` if you name it differently) and push this.
2. **On your working Anatase install**, from the repo root:
   `sudo scripts/collect-from-anatase.sh`, then commit `config/` and `modules/`. This
   replaces my guessed module list with the exact modules your laptop loads; without it the
   initrd probably cannot see your NVMe or GPU. It also gathers the firmware those drivers
   request into `firmware/` (git-ignored on purpose, see "Firmware and licensing").
3. Check the report it prints (or `scripts/check-android-config.sh config/anatase.config`).
   Add missing options as `kernel/config-overrides/CONFIG_*` files.
4. Tag and push: `git tag v0.1.0 && git push --tags`. The workflow runs
   (the kernel job can take a few hours) and publishes:
   `install.ps1`, `android-book4edge-payload.zip`, `android-book4edge-system.zip.001…`.
5. On Windows, in an **elevated** PowerShell:
   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   irm https://github.com/camotim/android-book4edge/releases/latest/download/install.ps1 -OutFile install.ps1
   .\install.ps1            # shrinks C: by 24 GB; use -PartitionSizeGB or -UseExistingPartition
   ```
   Disable Secure Boot, have your BitLocker key ready, and back up first. Boot via the
   firmware menu entry "rEFInd (Android)". Remove everything with `.\install.ps1 -Uninstall`.

## Firmware and licensing

The GPU/DSP/Wi-Fi firmware on a Snapdragon X laptop is largely proprietary (some is
extracted from Windows) and is **not** redistributable. `firmware/` is git-ignored. To
bundle it, run `tar -C firmware -czf firmware.tar.gz .`, host the file somewhere private and
set it as the `FIRMWARE_URL` repository secret; CI then adds it to `initrd.img` and
`vendor.img`. Those images then contain the blobs, so **keep the repo and its releases
private** (a private release can't be downloaded anonymously: fetch the three kinds of
assets with the browser or `gh release download`, put them next to `install.ps1`, and run it
from that folder; it uses local files when present).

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
- **Initrd module list/firmware** may be incomplete (see Setup step 2).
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
