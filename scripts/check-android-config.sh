#!/usr/bin/env bash
# Reports which options Android commonly needs are missing from a kernel config.
# usage: check-android-config.sh <config-file | /proc/config.gz> [--strict]
# Informational: the list is a practical subset, not the full AOSP requirement.
set -uo pipefail

f=${1:?usage: $0 <config-file|/proc/config.gz> [--strict]}
if [[ $f == *.gz ]]; then cfg=$(zcat "$f"); else cfg=$(cat "$f"); fi

missing=0
is_y()  { grep -q "^CONFIG_$1=y$" <<<"$cfg"; }
is_ym() { grep -Eq "^CONFIG_$1=(y|m)$" <<<"$cfg"; }

# Must be built in (needed before/at init)
for o in PSI CGROUPS MEMCG CGROUP_BPF BPF_SYSCALL BPF_JIT SECCOMP UTS_NS IPC_NS \
         PID_NS NET_NS ANDROID_BINDERFS FS_VERITY DMABUF_HEAPS EPOLL EVENTFD \
         TIMERFD SIGNALFD INOTIFY_USER NETFILTER_XTABLES_LEGACY; do
    if is_y "$o"; then echo "ok       $o"; else echo "MISSING  $o (needs =y)"; missing=1; fi
done

# Binder: C or Rust implementation
if is_y ANDROID_BINDER_IPC || is_y ANDROID_BINDER_IPC_RUST; then
    echo "ok       ANDROID_BINDER_IPC(_RUST)"
else
    echo "MISSING  ANDROID_BINDER_IPC or ANDROID_BINDER_IPC_RUST (needs =y)"; missing=1
fi

# Module or built in (initrd must load modules)
for o in FUSE_FS F2FS_FS EROFS_FS OVERLAY_FS EXFAT_FS BLK_DEV_LOOP TUN UHID \
         UNIX98_PTYS NETFILTER_XT_MATCH_OWNER NETFILTER_XT_TARGET_TPROXY \
         NETFILTER_XT_MATCH_QUOTA NETFILTER_XT_MATCH_BPF IP_NF_FILTER IP6_NF_FILTER \
         IP_NF_MANGLE IP6_NF_MANGLE IP_NF_RAW IP6_NF_RAW IP_NF_NAT IP6_NF_NAT \
         IP_NF_IPTABLES_LEGACY IP6_NF_IPTABLES_LEGACY \
         NET_CLS_BPF NET_ACT_BPF INET_DIAG TCP_CONG_BBR CRYPTO_LZ4 ZRAM; do
    if is_ym "$o"; then echo "ok       $o"; else echo "MISSING  $o (needs =y or =m)"; missing=1; fi
done

[[ ${2:-} == --strict && $missing -ne 0 ]] && exit 1
exit 0
