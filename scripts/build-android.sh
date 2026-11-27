#!/usr/bin/env bash
# Turns the stock Android 17 GSI zip into the images the installer ships:
#   system.img   patched GSI (unshared, grown, debug props)
#   vendor.img   built from vendor/ + config/fstab + firmware/
#   ramdisk.img  gzip cpio built from ramdisk/ (overlaid on / by the initrd)
# usage: sudo -E scripts/build-android.sh <gsi.zip> <out-dir>
set -euo pipefail

GSI_ZIP=${1:?usage: $0 <gsi.zip> <out-dir>}
OUT=${2:?usage: $0 <gsi.zip> <out-dir>}
HERE=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1091
. "$HERE/config/build.env"

[ "$(id -u)" -eq 0 ] || { echo "run as root (needs loop mounts)" >&2; exit 1; }

WORK=$(mktemp -d)
MNT=$WORK/mnt
cleanup() { mountpoint -q "$MNT" && umount "$MNT"; rm -rf "$WORK"; }
trap cleanup EXIT
mkdir -p "$OUT" "$MNT"

echo "== unpack GSI"
unzip -q "$GSI_ZIP" system.img build.prop -d "$WORK"
SYS=$WORK/system.img
if ! file "$SYS" | grep -qi 'ext[234] filesystem'; then
    echo "system.img is not a raw ext4 image (sparse or erofs?). Handle that first." >&2
    exit 1
fi

echo "== grow first (the GSI has only ~64 MB free), then unshare shared blocks"
# e2fsck exits 1 when it fixed something, which is expected here.
# Order matters: unsharing needs free space, so the image must be grown BEFORE it.
e2fsck -fy "$SYS" || [ $? -le 1 ]
truncate -s "+${SYSTEM_EXTRA_MB}M" "$SYS"
resize2fs "$SYS"
e2fsck -fy -E unshare_blocks "$SYS" || [ $? -le 1 ]
e2fsck -fy "$SYS" || [ $? -le 1 ]

echo "== patch system.img"
mount -o loop "$SYS" "$MNT"
PROP=$MNT/system/build.prop
[ -f "$PROP" ] || PROP=$MNT/build.prop
[ -f "$PROP" ] || { echo "build.prop not found in system image" >&2; exit 1; }
# Bring-up props: root adb, debuggable. Remove once the image boots reliably.
sed -i \
    -e 's/^ro\.debuggable=.*/ro.debuggable=1/' \
    -e 's/^ro\.adb\.secure=.*/ro.adb.secure=0/' \
    -e 's/^ro\.secure=.*/ro.secure=0/' \
    -e 's/^ro\.force\.debuggable=.*/ro.force.debuggable=1/' \
    "$PROP"
grep -E '^ro\.(debuggable|adb\.secure|secure|force\.debuggable)=' "$PROP"
sync
umount "$MNT"
e2fsck -fy "$SYS" || [ $? -le 1 ]
mv "$SYS" "$OUT/system.img"

echo "== vendor.img"
V=$WORK/vendor
mkdir -p "$V"
cp -a "$HERE/vendor/." "$V/"
mkdir -p "$V/etc" "$V/lib/modules" "$V/firmware"
cp "$HERE/config/fstab.$HARDWARE" "$V/etc/fstab.$HARDWARE"
if [ -d "$HERE/firmware" ]; then cp -a "$HERE/firmware/." "$V/firmware/"; fi
sed -i "s/@BUILD_DATE@/$(date -u +%s)/g; s/@HARDWARE@/$HARDWARE/g" "$V/build.prop"
VSIZE=$(( $(du -sm "$V" | cut -f1) + 64 ))
[ "$VSIZE" -ge 128 ] || VSIZE=128
rm -f "$OUT/vendor.img"
mke2fs -q -t ext4 -L vendor -b 4096 -d "$V" "$OUT/vendor.img" "${VSIZE}M"

echo "== ramdisk.img"
R=$WORK/ramdisk
mkdir -p "$R"
cp -a "$HERE/ramdisk/." "$R/"
mkdir -p "$R/first_stage_ramdisk"
cp "$HERE/config/fstab.$HARDWARE" "$R/fstab.$HARDWARE"
cp "$HERE/config/fstab.$HARDWARE" "$R/first_stage_ramdisk/fstab.$HARDWARE"
(cd "$R" && find . -mindepth 1 | cpio -o -H newc -R 0:0 --quiet | gzip -9 > "$OUT/ramdisk.img")

ls -lh "$OUT"
