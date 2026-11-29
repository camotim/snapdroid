#!/usr/bin/env bash
# Builds the QEMU test disk: GPT + one exFAT partition labelled ANDROID holding
# android/{system,vendor,ramdisk,userdata}.img: the same layout install.ps1 creates on the laptop.
# usage: sudo qemu/make-disk.sh <images-dir> <out-disk.img> [userdata-GB, default 2]
# <images-dir> needs system.img vendor.img ramdisk.img (the output of scripts/build-android.sh).
set -euo pipefail

IMGS=${1:?usage: $0 <images-dir> <out-disk.img> [userdata-GB]}
OUT=${2:?usage: $0 <images-dir> <out-disk.img> [userdata-GB]}
UD_GB=${3:-2}

[ "$(id -u)" -eq 0 ] || { echo "run as root (needs loop devices and a mount)" >&2; exit 1; }
for f in system vendor ramdisk; do
    [ -f "$IMGS/$f.img" ] || { echo "missing $IMGS/$f.img" >&2; exit 1; }
done
for t in sgdisk mkfs.exfat losetup mke2fs; do
    command -v "$t" >/dev/null || { echo "need $t (apt install gdisk exfatprogs e2fsprogs)" >&2; exit 1; }
done

used=$(( $(stat -c %s "$IMGS/system.img") + $(stat -c %s "$IMGS/vendor.img") + $(stat -c %s "$IMGS/ramdisk.img") ))
need_mb=$(( used / 1048576 + UD_GB * 1024 + 768 ))

rm -f "$OUT"
truncate -s "${need_mb}M" "$OUT"
sgdisk -o -n 1:0:0 -t 1:0700 -c 1:ANDROID "$OUT" >/dev/null

LOOP=$(losetup -fP --show "$OUT")
MNT=$(mktemp -d)
cleanup() {
    mountpoint -q "$MNT" && umount "$MNT"
    losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

for _ in $(seq 1 50); do [ -b "${LOOP}p1" ] && break; sleep 0.1; done
[ -b "${LOOP}p1" ] || { echo "partition ${LOOP}p1 did not appear" >&2; exit 1; }

mkfs.exfat -L ANDROID "${LOOP}p1" >/dev/null
mount -t exfat "${LOOP}p1" "$MNT"
mkdir -p "$MNT/android"
cp "$IMGS/system.img" "$IMGS/vendor.img" "$IMGS/ramdisk.img" "$MNT/android/"
truncate -s "${UD_GB}G" "$MNT/android/userdata.img"
mke2fs -q -t ext4 -L userdata -F "$MNT/android/userdata.img"
sync
echo "wrote $OUT ($(du -h "$OUT" | cut -f1) on disk, ${need_mb} MB)"
