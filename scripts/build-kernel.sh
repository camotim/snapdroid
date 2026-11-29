#!/usr/bin/env bash
# Builds the Anatase kernel (anatase-org/patchwork) with plain kbuild: NO RPM packaging.
# Runs INSIDE a fedora:<N> aarch64 container (see .github/workflows/build.yml).
#
# Why not `make -C redhat dist-srpm` as the patchwork README says: that flow needs the
# upstream linux-X.Y.y branch/tags ("Missing an linux-7.3.y branch" on a shallow clone) and
# its packaging is far more than we need. We only want vmlinuz.efi, the modules and one DTB.
#
# Config: config/anatase.config (the /proc/config.gz of your WORKING Anatase install, collected
# by scripts/collect-from-anatase.sh) is the ground truth. Without it we try to merge the Fedora
# config fragments, then refuse to continue unless the Snapdragon essentials are present.
# kernel/config-overrides/*.config is appended on top (Android needs: C binder, legacy iptables...).
#
# Outputs in $OUT: vmlinuz.efi book4edge.dtb release modules.tar config
#                  patchwork-commit.txt android-config-report.txt
# Env: SKIP_DEPS=1 PATCHWORK_SRC=<existing checkout> STOP_AFTER_CONFIG=1 KEEP_DEBUG=1
#      SANITY_IGNORE="CONFIG names to skip in the sanity check" (experiments only)
set -euo pipefail

REPO_DIR=${REPO_DIR:-/repo}
OUT=${OUT:-/out}
BUILD_DIR=${BUILD_DIR:-/build}
# shellcheck disable=SC1091
. "$REPO_DIR/config/build.env"

die() { echo "ERROR: $*" >&2; exit 1; }

if [ "${SKIP_DEPS:-0}" != 1 ]; then
    dnf -y install git make gcc flex bison bc openssl-devel elfutils-libelf-devel \
        perl-interpreter rsync python3 kmod xz zstd cpio findutils which rpm-build \
        hostname diffutils ncurses-devel tar gawk
    [ "${KEEP_DEBUG:-0}" = 1 ] && dnf -y install dwarves
fi

mkdir -p "$BUILD_DIR" "$OUT"
if [ -n "${PATCHWORK_SRC:-}" ]; then
    SRC=$PATCHWORK_SRC
else
    SRC=$BUILD_DIR/patchwork
    # The tree has ~13 git submodules under drivers/custom; Kconfig sources some of them, so a
    # clone without them fails with "can't open file drivers/custom/evdi/module/Kconfig".
    git clone --depth 1 --branch "$PATCHWORK_BRANCH" --single-branch \
        --recurse-submodules --shallow-submodules --jobs 8 "$PATCHWORK_REPO" "$SRC"
fi
cd "$SRC"
git rev-parse HEAD 2>/dev/null | tee "$OUT/patchwork-commit.txt" || true

# Extra kernel patches (kernel/patches/*.patch); a stale one is skipped with a warning
shopt -s nullglob
for p in "$REPO_DIR"/kernel/patches/*.patch; do
    if git apply --check "$p" 2>/dev/null; then
        git apply "$p"; echo "applied $(basename "$p")"
    else
        echo "WARNING: $(basename "$p") does not apply to this tree, skipped" >&2
    fi
done

# ---- configuration -------------------------------------------------------------------------
if [ -f "$REPO_DIR/config/anatase.config" ]; then
    echo "== using config/anatase.config (your working Anatase kernel's config)"
    cp "$REPO_DIR/config/anatase.config" .config
else
    echo "== no config/anatase.config: merging the Fedora config fragments (fallback)"
    # Its final consistency check may fail; only the merged file matters here.
    make -C redhat dist-configs DIST=".fc${FEDORA_RELEASE}" VERSION_ON_UPSTREAM=0 || true
    GEN=$(ls redhat/configs/kernel-[0-9]*-aarch64.config 2>/dev/null | head -n1 || true)
    [ -n "$GEN" ] || die "could not generate a Fedora aarch64 config; commit config/anatase.config"
    cp "$GEN" .config
fi
for f in "$REPO_DIR"/kernel/config-overrides/*.config; do
    echo "== overrides: $(basename "$f")"
    cat "$f" >> .config
done
if [ "${KEEP_DEBUG:-0}" != 1 ]; then
    # Debug info + BTF + signing every module cost hours and gigabytes of disk and are not needed here
    # (CONFIG_MODULE_SIG stays on but MODULE_SIG_FORCE is off, so unsigned modules still load)
    scripts/config --file .config -d DEBUG_INFO_BTF -d DEBUG_INFO_BTF_MODULES \
        -d DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT -d DEBUG_INFO_DWARF4 -d DEBUG_INFO_DWARF5 \
        -e DEBUG_INFO_NONE -d MODULE_SIG_ALL
fi
make ARCH=arm64 olddefconfig

# ---- sanity: refuse to build a kernel that cannot boot this laptop or Android ---------------
has() { grep -Eq "^CONFIG_$1=($2)$" .config; }
bad=0
for o in SCSI_UFSHCD SCSI_UFS_QCOM PHY_QCOM_QMP_UFS DRM_MSM QCOM_Q6V5_PAS I2C_QCOM_GENI \
         EXFAT_FS BLK_DEV_LOOP OVERLAY_FS; do
    case " ${SANITY_IGNORE:-} " in *" $o "*|*" CONFIG_$o "*) continue ;; esac
    has "$o" 'y|m' || { echo "MISSING CONFIG_$o (needs =y or =m)" >&2; bad=1; }
done
has ANDROID_BINDER_IPC y || has ANDROID_BINDER_IPC_RUST y || { echo "MISSING Android binder (needs =y)" >&2; bad=1; }
has ANDROID_BINDERFS y || { echo "MISSING CONFIG_ANDROID_BINDERFS (needs =y)" >&2; bad=1; }
if [ "$bad" = 1 ]; then
    die "essential options missing. Commit config/anatase.config (zcat /proc/config.gz on the working Anatase install, or run scripts/collect-from-anatase.sh) so the build uses the kernel config that is known to boot."
fi
cp .config "$OUT/config"
"$REPO_DIR/scripts/check-android-config.sh" .config | tee "$OUT/android-config-report.txt" || true
[ "${STOP_AFTER_CONFIG:-0}" = 1 ] && { echo "STOP_AFTER_CONFIG=1: config is fine"; exit 0; }

# ---- build ---------------------------------------------------------------------------------
if grep -q '^CONFIG_EFI_ZBOOT=y' .config; then IMG=vmlinuz.efi; else IMG=Image; fi
df -h . || true
make ARCH=arm64 -j"$(nproc)" "$IMG" modules dtbs
KVER=$(make -s ARCH=arm64 kernelrelease)
echo "$KVER" > "$OUT/release"

ROOT=$BUILD_DIR/root
rm -rf "$ROOT"; mkdir -p "$ROOT"
make ARCH=arm64 modules_install INSTALL_MOD_PATH="$ROOT" INSTALL_MOD_STRIP=1
make ARCH=arm64 dtbs_install INSTALL_DTBS_PATH="$ROOT/dtb"
cp .config "$ROOT/lib/modules/$KVER/config"

cp "arch/arm64/boot/$IMG" "$OUT/vmlinuz.efi"
DTB=$(find "$ROOT/dtb" -name "$DTB_NAME" | head -n1)
if [ -z "$DTB" ]; then
    echo "DTB $DTB_NAME not found. Samsung DTBs in this build:" >&2
    find "$ROOT/dtb" -name '*samsung*book4*.dtb' >&2 || true
    exit 1
fi
cp "$DTB" "$OUT/book4edge.dtb"
tar -C "$ROOT" --exclude="lib/modules/$KVER/build" --exclude="lib/modules/$KVER/source" \
    -cf "$OUT/modules.tar" "lib/modules/$KVER"
ls -lh "$OUT"
