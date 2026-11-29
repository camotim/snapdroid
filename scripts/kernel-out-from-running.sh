#!/usr/bin/env bash
# Local shortcut: make a "kernel-out" directory (what build-initrd.sh and qemu/run.sh expect)
# from the Anatase kernel that is RUNNING on this machine, so you can iterate on the initrd and
# the QEMU test without waiting for the CI kernel build.
# usage: sudo scripts/kernel-out-from-running.sh <kernel-out-dir>
set -euo pipefail
OUT=${1:?usage: $0 <kernel-out-dir>}
KVER=$(uname -r)
mkdir -p "$OUT"
echo "$KVER" > "$OUT/release"
VMLINUZ=/lib/modules/$KVER/vmlinuz
[ -f "$VMLINUZ" ] || VMLINUZ=/boot/vmlinuz-$KVER
[ -f "$VMLINUZ" ] || { echo "no vmlinuz for $KVER found" >&2; exit 1; }
cp "$VMLINUZ" "$OUT/vmlinuz.efi"
tar -C / -cf "$OUT/modules.tar" "lib/modules/$KVER"
echo "kernel-out ready in $OUT (release $KVER)"
