#!/usr/bin/env bash
# Builds initrd.img: static busybox + the init script + the kernel modules named
# in modules/initrd.list (with dependencies, decompressed) + firmware/.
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
names=$(sed -e 's/#.*//' "$HERE/modules/initrd.list" | tr -s ' \t' '\n' | grep -v '^$' || true)
: > "$WORK/paths"
: > "$T/etc/modules.list"
for m in $names; do
    echo "$m" >> "$T/etc/modules.list"
    modprobe -d "$KROOT" -S "$KVER" --show-depends "$m" 2>/dev/null \
        | awk '$1=="insmod"{print $2}' >> "$WORK/paths" || true
done
sort -u "$WORK/paths" | while read -r p; do
    rel=${p#"$KROOT"/}
    mkdir -p "$T/$(dirname "$rel")"
    case $p in
        *.ko.xz)  xz -dc "$p"   > "$T/${rel%.xz}" ;;
        *.ko.zst) zstd -dcq "$p" > "$T/${rel%.zst}" ;;
        *.ko)     cp "$p" "$T/$rel" ;;
    esac
done
cp "$KROOT/lib/modules/$KVER"/modules.builtin* "$KROOT/lib/modules/$KVER/modules.order" \
   "$T/lib/modules/$KVER/" 2>/dev/null || true
depmod -b "$T" "$KVER"
echo "   $(find "$T/lib/modules" -name '*.ko' | wc -l) modules in initrd"

if [ -d "$HERE/firmware" ]; then
    cp -a "$HERE/firmware/." "$T/lib/firmware/"
fi

( cd "$T" && find . -print0 | cpio --null -o -H newc -R 0:0 --quiet | zstd -T0 -12 -q ) > "$OUT"
ls -lh "$OUT"
