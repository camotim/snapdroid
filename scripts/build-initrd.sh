#!/usr/bin/env bash
# Builds initrd.img: static busybox + the init script + the kernel modules named in
# modules/storage.list (stage 1) and modules/late.list (stage 2), with dependencies,
# decompressed, + firmware/ (redistributable linux-firmware files only).
# Samsung-signed firmware is NOT baked in: install.ps1 copies it to the exFAT volume and the
# initrd loads it from there.
# usage: scripts/build-initrd.sh <kernel-out-dir> <output-initrd.img>
# Needs on the build host: busybox-static kmod cpio zstd xz-utils (aarch64 host).
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
KOUT=${1:?usage: $0 <kernel-out-dir> <output-initrd.img>}
OUT=${2:?usage: $0 <kernel-out-dir> <output-initrd.img>}
KVER=$(cat "$KOUT/release")

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
KROOT=$WORK/kroot
T=$WORK/initrd
mkdir -p "$KROOT" "$T"/{bin,sbin,etc,proc,sys,dev,mnt,lower,newroot,upper,tmp} \
         "$T/lib/modules/$KVER" "$T/lib/firmware"
tar -C "$KROOT" -xf "$KOUT/modules.tar"

BB=$(command -v busybox || true)
[ -n "$BB" ] && file -L "$BB" | grep -q 'statically linked' \
    || { echo "need a statically linked busybox (apt install busybox-static)" >&2; exit 1; }
install -m755 "$BB" "$T/bin/busybox"
ln -s busybox "$T/bin/sh"
install -m755 "$HERE/initrd/init" "$T/init"

echo "== modules"
: > "$WORK/paths"
for stage in storage late qemu; do
    LIST=$HERE/modules/$stage.list
    if [ ! -f "$LIST" ]; then
        [ "$stage" = qemu ] && continue   # optional: only for the QEMU test
        echo "missing $LIST" >&2; exit 1
    fi
    : > "$T/etc/modules.$stage"
    for m in $(sed -e 's/#.*//' "$LIST" | tr -s ' \t' '\n' | grep -v '^$' || true); do
        echo "$m" >> "$T/etc/modules.$stage"
        modprobe -d "$KROOT" -S "$KVER" --show-depends "$m" 2>/dev/null \
            | awk '$1=="insmod"{print $2}' >> "$WORK/paths" || true
    done
done
sort -u "$WORK/paths" | while read -r p; do
    rel=${p#"$KROOT"/}
    mkdir -p "$T/$(dirname "$rel")"
    case $p in
        *.ko.xz)  xz -dc "$p"    > "$T/${rel%.xz}" ;;
        *.ko.zst) zstd -dcq "$p" > "$T/${rel%.zst}" ;;
        *.ko)     cp "$p" "$T/$rel" ;;
    esac
done
cp "$KROOT/lib/modules/$KVER"/modules.builtin* "$KROOT/lib/modules/$KVER/modules.order" \
   "$T/lib/modules/$KVER/" 2>/dev/null || true
depmod -b "$T" "$KVER"
echo "   $(find "$T/lib/modules" -name '*.ko' | wc -l) modules in initrd"
# A module named in a list but absent from this kernel is only worth a warning
for stage in storage late qemu; do
    [ -f "$T/etc/modules.$stage" ] || continue
    while read -r m; do
        modprobe -d "$KROOT" -S "$KVER" --show-depends "$m" >/dev/null 2>&1 \
            || echo "   note: $m (modules.$stage) not found as a module; fine if it is built in"
    done < "$T/etc/modules.$stage"
done

if [ -d "$HERE/firmware" ]; then
    cp -a "$HERE/firmware/." "$T/lib/firmware/"
fi

( cd "$T" && find . -print0 | cpio --null -o -H newc -R 0:0 --quiet | zstd -T0 -12 -q ) > "$OUT"
ls -lh "$OUT"
