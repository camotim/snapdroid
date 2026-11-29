# QEMU test target (generic aarch64, before any Snapdragon-specific work)

Boots the **same** `system.img`, `vendor.img`, `ramdisk.img`, `userdata.img` and the same initrd
as the laptop, on a generic QEMU `virt` machine, so the Android-side changes can be tested without
the hardware. With `androidimg.qemu=1` the initrd skips only what is Snapdragon-specific
(stage 2 modules: msm, remoteprocs, charger; and the Samsung firmware) and loads virtio instead.

What this does test: exFAT image discovery, loop mounts, the ramdisk overlay, the vendor and
userdata mounts, `switch_root`, and above all **whether Android's first-stage init accepts this
layout**: the biggest unknown in the project. What it cannot test: GPU/display HALs on the real
Adreno, audio, battery, touchpad, firmware, the Snapdragon device tree, suspend.

## Acceleration: KVM only where it exists

`qemu/run.sh --accel auto` (default) uses KVM when the host is aarch64 **and** `/dev/kvm` is
usable, otherwise TCG (software emulation, slow but fine for a boot check). `--accel kvm` refuses
to fall back silently. **GitHub-hosted runners, arm64 ones included, have no KVM, so CI always
passes `--accel tcg`.** Locally, a Snapdragon X Linux install usually cannot use KVM either (the
firmware starts Linux at EL1), so expect TCG there too unless you use another aarch64 host.

## In CI

The `qemu-smoke` job (`.github/workflows/build.yml`) builds the images, makes the exFAT test disk,
boots with TCG, and passes when the initrd hands over **and** Android's first-stage init starts.
It also reports whether the second stage ran and our `init.book4edge.rc` executed. The serial
log is uploaded as the `qemu-serial-log` artifact, pass or fail.

- Run it alone: *Actions → build → Run workflow* with `qemu_only` ticked (kernel, initrd and QEMU
  smoke test only, no packaging or release).
- It runs on `ubuntu-24.04-arm` by default. If the runner runs out of disk, set the repository
  variable `QEMU_RUNNER=ubuntu-24.04` (x86 host, still TCG, more disk).
- It is independent of the release job, so a failing smoke test does not block a release.

## Locally (fast loop)

On a Linux host with `qemu-system-arm qemu-efi-aarch64 exfatprogs gdisk e2fsprogs cpio` (and
`busybox-static kmod zstd xz-utils` for the initrd):

```bash
# 1. images from the GSI (what CI does)
sudo -E scripts/build-android.sh gsi.zip images

# 2. kernel + initrd: either take them from a CI run / release ...
#    (payload/vmlinuz.efi and payload/initrd.img) ... or from the Anatase kernel running here:
sudo scripts/kernel-out-from-running.sh kernel-out
scripts/build-initrd.sh kernel-out initrd.img

# 3. the exFAT test disk (same layout install.ps1 creates)
sudo qemu/make-disk.sh images android-test.img 2

# 4. boot: headless smoke test, or a window
qemu/run.sh --smoke --kernel kernel-out/vmlinuz.efi --initrd initrd.img --disk android-test.img
qemu/run.sh --gui   --kernel kernel-out/vmlinuz.efi --initrd initrd.img --disk android-test.img
```

If the smoke test fails, read `qemu-serial.log`: `[android-initrd] FATAL ...` lines come from our
initrd (it stops and offers a shell in `--gui` mode); `init:` lines come from Android. Add
`--append androidimg.shell=1` to stop after stage 1 and poke around.

## Notes

- Untested here: QEMU could not be installed in the sandbox this was written in, so the
  command line was checked against a stub QEMU only (marker detection, the accel guard and the
  argument assembly), never against a real boot. Expect to adjust it on first use.
- The kernel is the Anatase kernel (Fedora-derived config), which carries the virtio drivers
  (as modules or built in). `-bios` UEFI firmware + `-kernel` lets the EFI stub boot it, exactly
  as on the laptop, but QEMU supplies its own device tree.
- The test disk's `userdata.img` is a fresh ext4 file, so first boot always starts from scratch.
