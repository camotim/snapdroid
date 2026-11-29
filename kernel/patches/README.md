# Kernel patches applied on top of the Anatase tree

`scripts/build-kernel.sh` applies every `*.patch` here with `git apply --check` first and skips
(with a warning) any that no longer apply, so a rebase of the Anatase branch cannot break CI.
Config changes live in `../config-overrides/*.config` (appended to the kernel `.config`).

| Patch | Why |
|---|---|
| `0004-mm-page_alloc-never-count-more-free-CMA-than-the-zone.patch` | From ciscobugger/book4-edge-linux (GPL-2.0, authorship kept). On this board `NR_FREE_CMA_PAGES` drifts far past the 128 MB CMA pool during uptime, usable free memory goes negative, kswapd and atomic allocations fail and the desktop freezes with GBs free. A workaround, not a root-cause fix. Android is memory-hungry (lmkd, zram), so it is worth carrying. Verified here only to apply cleanly on Anatase's 7.3.4 tree. |

Checked and not needed: his UFS patch (`THGJFJT2T85BAT0A` no-timestamp quirk) is already in the
Anatase tree, and the Elan touchpad node (`touchpad@15`, `hid-descr-addr = <0x1>`) is already in
Anatase's `x1p42100-samsung-galaxy-book4-edge-15.dts`.
