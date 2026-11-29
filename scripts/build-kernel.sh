#!/usr/bin/env bash
# Builds the Anatase kernel (anatase-org/patchwork) as Fedora RPMs and extracts
# the pieces we need. Runs INSIDE a fedora:<N> aarch64 container, see
# .github/workflows/build.yml.
#
# Outputs in $OUT: vmlinuz.efi book4edge.dtb release modules.tar
#                  patchwork-commit.txt android-config-report.txt
set -euo pipefail

REPO_DIR=${REPO_DIR:-/repo}
OUT=${OUT:-/out}
# shellcheck disable=SC1091
. "$REPO_DIR/config/build.env"

dnf -y install git make gcc rpm-build rpmdevtools dnf-plugins-core cpio xz zstd \
    findutils which kmod perl-interpreter

mkdir -p /build "$OUT"
cd /build
git clone --depth 1 --branch "$PATCHWORK_BRANCH" --single-branch "$PATCHWORK_REPO" patchwork
cd patchwork
git rev-parse HEAD | tee "$OUT/patchwork-commit.txt"

# Optional per-option overrides, one file per option, same format as
# redhat/configs/fedora/generic/CONFIG_*. Empty by default.
applied=0
if compgen -G "$REPO_DIR/kernel/config-overrides/CONFIG_*" >/dev/null; then
    cp -v "$REPO_DIR"/kernel/config-overrides/CONFIG_* redhat/configs/fedora/generic/
    applied=1
fi

# Extra patches (kernel/patches/*.patch). A patch that no longer applies is skipped with a
# warning so a rebase of the Anatase branch cannot break the build. They are committed because
# `make dist-srpm` builds its source tarball from git.
shopt -s nullglob
for p in "$REPO_DIR"/kernel/patches/*.patch; do
    if git apply --check "$p" 2>/dev/null; then
        git apply "$p"
        applied=1
        echo "applied $(basename "$p")"
    else
        echo "WARNING: $(basename "$p") does not apply to this tree, skipped" >&2
    fi
done
shopt -u nullglob
if [ "$applied" = 1 ]; then
    git add -A
    git -c user.name="snapdroid CI" -c user.email="ci@invalid" commit -q -m "snapdroid: kernel/patches"
fi

# Same command as the patchwork README
make -C redhat dist-srpm -j"$(nproc)" \
    DIST=".fc${FEDORA_RELEASE}" DISTLOCALVERSION=.anatase BUILD=1

SRPM=$(find redhat -name 'kernel-*.src.rpm' | head -n1)
[ -n "$SRPM" ] || { echo "dist-srpm produced no source RPM" >&2; exit 1; }
dnf -y builddep "$SRPM"

rpmbuild --rebuild "$SRPM" --target aarch64 \
    --without debug --without debuginfo --without doc --without perf \
    --without tools --without bpftool --without selftests \
    --without headers --without cross_headers \
    --define "_topdir /build/rpmbuild"

ROOT=/build/root
mkdir -p "$ROOT"
for rpm in $(ls /build/rpmbuild/RPMS/aarch64/*.rpm \
             | grep -E '/kernel-(core|modules|modules-core|modules-extra)-[0-9]'); do
    echo "extracting $rpm"
    (cd "$ROOT" && rpm2cpio "$rpm" | cpio -idm --quiet)
done

KVER=$(ls "$ROOT/lib/modules" | head -n1)
echo "$KVER" > "$OUT/release"

VMLINUZ="$ROOT/lib/modules/$KVER/vmlinuz"
[ -f "$VMLINUZ" ] || VMLINUZ=$(ls "$ROOT"/boot/vmlinuz-* | head -n1)
cp "$VMLINUZ" "$OUT/vmlinuz.efi"

DTB=$(find "$ROOT" -name "$DTB_NAME" | head -n1)
if [ -z "$DTB" ]; then
    echo "DTB $DTB_NAME not found. Samsung DTBs in this build:" >&2
    find "$ROOT" -name '*samsung*book4*.dtb' >&2 || true
    exit 1
fi
cp "$DTB" "$OUT/book4edge.dtb"

tar -C "$ROOT" -cf "$OUT/modules.tar" "lib/modules/$KVER"

# Informational only: which Android-required options this kernel lacks
"$REPO_DIR/scripts/check-android-config.sh" "$ROOT/lib/modules/$KVER/config" \
    | tee "$OUT/android-config-report.txt" || true

ls -lh "$OUT"
