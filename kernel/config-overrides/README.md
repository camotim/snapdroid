# Kernel config overrides

Every `*.config` file here is appended to the kernel `.config` by `scripts/build-kernel.sh` (later
lines win), followed by `make olddefconfig`. `android.config` holds what Android needs that the
Fedora-derived Anatase config lacks:

- **C binder** (`ANDROID_BINDER_IPC=y`, `BINDERFS`) instead of the Rust binder, and `RUST` off, so CI
  needs no Rust toolchain. Fedora's config enables only the Rust binder on aarch64.
- **`NETFILTER_XTABLES_LEGACY=y`** (+ raw/nat tables): Fedora has iptables-nft only; Android's
  netd uses the legacy xtables interface. This pulls in `IP_NF_FILTER/MANGLE` and the IPv6 tables.
- **`F2FS_FS=m`** for the userdata filesystem.

These were checked to survive `olddefconfig` against the Fedora config fragments (in a sandbox
with a host compiler); the real arm64 build has not been run.
