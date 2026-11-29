#!/usr/bin/env bash
# Boots the Android images on a generic QEMU aarch64 "virt" machine, with KVM when this host is
# aarch64 and /dev/kvm is usable (otherwise TCG software emulation: slow but fine for a boot check).
# CI always passes --accel tcg: GitHub-hosted runners (arm64 included) do not offer KVM.
# This exercises everything except the Snapdragon-specific parts: the initrd's exFAT image
# discovery, loop mounts, ramdisk overlay, vendor/userdata mounts, switch_root and Android's
# first-stage init. See qemu/README.md.
#
# usage: qemu/run.sh --kernel vmlinuz.efi --initrd initrd.img --disk android-test.img
#                    [--smoke | --gui] [--log FILE] [--timeout SEC] [--mem MB] [--smp N]
#                    [--accel auto|kvm|tcg] [--append "extra kernel args"]
set -euo pipefail

KERNEL= INITRD= DISK= MODE=gui LOG=qemu-serial.log TIMEOUT=900 MEM=4096 SMP=4 ACCEL=auto EXTRA=
while [ $# -gt 0 ]; do
    case $1 in
        --kernel) KERNEL=$2; shift 2 ;;
        --initrd) INITRD=$2; shift 2 ;;
        --disk) DISK=$2; shift 2 ;;
        --smoke) MODE=smoke; shift ;;
        --gui) MODE=gui; shift ;;
        --log) LOG=$2; shift 2 ;;
        --timeout) TIMEOUT=$2; shift 2 ;;
        --mem) MEM=$2; shift 2 ;;
        --smp) SMP=$2; shift 2 ;;
        --accel) ACCEL=$2; shift 2 ;;
        --append) EXTRA=$2; shift 2 ;;
        -h|--help) sed -n 2,13p "$0"; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done
for v in KERNEL INITRD DISK; do
    [ -n "${!v}" ] && [ -f "${!v}" ] || { echo "--${v,,} is required and must exist" >&2; exit 2; }
done
command -v qemu-system-aarch64 >/dev/null || { echo "need qemu-system-aarch64 (apt install qemu-system-arm)" >&2; exit 1; }

FW=
for f in /usr/share/qemu-efi-aarch64/QEMU_EFI.fd /usr/share/edk2/aarch64/QEMU_EFI.fd /usr/share/AAVMF/AAVMF_CODE.fd; do
    [ -f "$f" ] && { FW=$f; break; }
done
[ -n "$FW" ] || { echo "need aarch64 UEFI firmware (apt install qemu-efi-aarch64)" >&2; exit 1; }

case $ACCEL in
    auto)
        if [ "$(uname -m)" = aarch64 ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then ACCEL=kvm; else ACCEL=tcg; fi ;;
    kvm)
        # Never fall back silently: GitHub's arm64 runners have no /dev/kvm, so CI passes --accel tcg
        if [ "$(uname -m)" != aarch64 ] || ! { [ -r /dev/kvm ] && [ -w /dev/kvm ]; }; then
            echo "--accel kvm requested but this host is not aarch64 with a usable /dev/kvm" >&2; exit 1
        fi ;;
    tcg) ;;
    *) echo "--accel must be auto, kvm or tcg" >&2; exit 2 ;;
esac
if [ "$ACCEL" = kvm ]; then CPU=host; ACCEL_ARG=kvm; else CPU=max; ACCEL_ARG=tcg,thread=multi; fi

# No Snapdragon parameters here (no efi=noruntime / clk_ignore_unused); androidimg.qemu=1
# makes the initrd skip the Snapdragon-only stage 2 and the Samsung firmware.
CMDLINE="console=ttyAMA0 earlycon loglevel=7 printk.devkmsg=on androidboot.hardware=book4edge androidboot.selinux=permissive androidboot.verifiedbootstate=orange androidimg.dir=android androidimg.qemu=1 $EXTRA"

CMD=(qemu-system-aarch64 -M virt,gic-version=max -accel "$ACCEL_ARG" -cpu "$CPU" -smp "$SMP" -m "$MEM"
     -bios "$FW" -kernel "$KERNEL" -initrd "$INITRD" -append "$CMDLINE"
     -drive "if=none,id=hd0,file=$DISK,format=raw" -device virtio-blk-pci,drive=hd0
     -netdev user,id=n0 -device virtio-net-pci,netdev=n0
     -device virtio-gpu-pci -device qemu-xhci -device usb-kbd -device usb-tablet)

echo "accel=$ACCEL cpu=$CPU mem=${MEM}M smp=$SMP firmware=$FW"

if [ "$MODE" = gui ]; then
    exec "${CMD[@]}" -serial mon:stdio -display gtk
fi

# ---- smoke test: headless, serial to $LOG, look for markers ----
: > "$LOG"
"${CMD[@]}" -display none -monitor none -serial "file:$LOG" >/dev/null 2>&1 &
QPID=$!
trap 'kill "$QPID" 2>/dev/null || true' EXIT

M_INITRD='[android-initrd] handing over to Android init'
M_FIRST='init first stage started'
M_SECOND='init second stage started'
M_RC='book4edge: ramdisk init rc loaded'

start=$SECONDS
while kill -0 "$QPID" 2>/dev/null && [ $((SECONDS - start)) -lt "$TIMEOUT" ]; do
    sleep 5
    grep -qF '[android-initrd] FATAL' "$LOG" && break
    grep -q 'Kernel panic' "$LOG" && break
    grep -qF "$M_RC" "$LOG" && break
done
kill "$QPID" 2>/dev/null || true
wait "$QPID" 2>/dev/null || true

seen() { grep -qF "$1" "$LOG" && echo yes || echo NO; }
echo "---- smoke test result ($((SECONDS - start))s) ----"
echo "initrd handed over to Android init : $(seen "$M_INITRD")"
echo "Android init first stage started   : $(seen "$M_FIRST")"
echo "Android init second stage started  : $(seen "$M_SECOND")"
echo "ramdisk init rc executed           : $(seen "$M_RC")"

if grep -qF "$M_INITRD" "$LOG" && grep -qF "$M_FIRST" "$LOG"; then
    echo "PASS (initrd + first-stage init). Full log: $LOG"
    exit 0
fi
echo "FAIL. Last lines of $LOG:"
tail -n 40 "$LOG"
exit 1
