#!/usr/bin/env bash
# Run on your WORKING Anatase Linux install, from the repo root:
#   sudo scripts/collect-from-anatase.sh
# Collects what CI cannot know about your laptop. Commit config/ and modules/;
# do NOT commit firmware/ (proprietary, see README), package it instead:
#   tar -C firmware -czf firmware.tar.gz .
#   config/cmdline.txt     kernel command line (minus root/boot-specific params)
#   config/anatase.config  the running kernel's config (compare with check-android-config.sh)
#   modules/lsmod-anatase.txt  modules currently loaded: a REFERENCE to compare with
#                          modules/storage.list and modules/late.list (not used directly)
#   firmware/              redistributable linux-firmware files those modules request.
#                          Samsung-signed files (.../SAMSUNG/...) are skipped: install.ps1
#                          takes them from your own Windows install.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p config modules firmware

echo "== cmdline"
tr ' ' '\n' </proc/cmdline \
  | grep -Ev '^(BOOT_IMAGE|root|rootflags|rootfstype|initrd|resume|rd\..*|systemd\..*|rhgb|quiet|splash|ro|rw|LANG|SYSFONT|KEYTABLE)(=|$)' \
  | tr '\n' ' ' > config/cmdline.txt
cat config/cmdline.txt; echo

echo "== kernel config"
if [ -r /proc/config.gz ]; then zcat /proc/config.gz > config/anatase.config
else cp "/boot/config-$(uname -r)" config/anatase.config; fi
scripts/check-android-config.sh config/anatase.config || true

echo "== loaded modules"
lsmod | awk 'NR>1{print $1}' | sort > modules/lsmod-anatase.txt
wc -l modules/lsmod-anatase.txt

echo "== firmware"
fwlist=$(mktemp)
# 1. firmware named by the loaded modules
while read -r m; do modinfo -F firmware "$m" 2>/dev/null; done < modules/lsmod-anatase.txt >> "$fwlist"
# 2. firmware named in the device tree (remoteproc/adreno/etc.)
find /proc/device-tree -name 'firmware-name' -exec cat {} + 2>/dev/null | tr '\0' '\n' >> "$fwlist"
sort -u "$fwlist" | while read -r fw; do
    [ -n "$fw" ] || continue
    case $fw in */SAMSUNG/*) echo "skip (Samsung-signed, comes from Windows): $fw"; continue ;; esac
    case $fw in ath12k/*/board-2.bin) echo "skip (board file must be built locally): $fw"; continue ;; esac
    for cand in "/lib/firmware/$fw" "/lib/firmware/$fw.zst" "/lib/firmware/$fw.xz"; do
        if [ -e "$cand" ]; then
            (cd /lib/firmware && cp -aL --parents "${cand#/lib/firmware/}" "$OLDPWD/firmware/")
            break
        fi
    done
done
rm -f "$fwlist"
du -sh firmware
echo "Done. Review, then commit config/ and firmware/. Merge anything missing from"
echo "modules/lsmod-anatase.txt into modules/storage.list or modules/late.list by hand."
