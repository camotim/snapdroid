# Review of the earlier Gemini conversation (plan for Android on UEFI/ARM64)

What was adopted, what was changed, and why. Checked against the Android docs on
source.android.com and the kernel/initrd design in this repo.

| Gemini suggestion | Status here |
|---|---|
| rEFInd on its own ESP, UEFI priority 1, Windows 2nd | Adopted as `install.ps1 -SeparateEsp` (needs a FAT32 volume labelled `ANDROID_ESP`) |
| Boot through any firmware path | Matches the user's laptop; the `bootmgfw.efi` takeover was removed |
| Keep system/vendor/ramdisk as `.img` on exFAT | Adopted: the initrd loop-mounts them (`initrd/init`) |
| Mount them from `fstab` with a `loop` flag | Not used. I know of no `loop` flag in Android's fs_mgr; the initrd mounts everything before `init` starts |
| exFAT driver must be built into the kernel | Not needed: Anatase builds it as a module and the initrd loads it first |
| `dtb=` in the rEFInd options | Adopted (`CONFIG_EFI_ARMSTUB_DTB_LOADER=y`). The stub ignores `dtb=` under Secure Boot, so Secure Boot must be off anyway |
| `firmware_class.path=/vendor/firmware` | Replaced: the initrd copies `<dir>/firmware` to `/lib/firmware` (and to the new root) |
| Touch/keyboard IDC with `touch.deviceType = none` | Not used: `none` is not a documented value. A minimal `device.internal = 1` IDC is shipped for the keyboard; the touchpad needs none |
| Desktop mode via build.prop (`persist.wm.debug.desktop_mode`, `ro.build.characteristics=desktop`) | Replaced by the documented framework-res overlay flags in `overlay-src/`; unverified for Android 17 |
| `android.hardware.type.pc` | Not added (side effects on app behaviour unchecked); `freeform_window_management` and `faketouch` are |
| Software rendering first, Mesa later | Same plan |
| Copy firmware into `vendor/firmware` from Linux | Replaced: Samsung-signed blobs come from the user's own Windows install at install time |

The vendor-tree diagram (`diagram.svg`) matches `vendor/` here except for the HAL binaries, which
still have to be built from AOSP.
