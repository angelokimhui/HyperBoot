# Xiaomi 15 (dada) port: work in progress

Target: HyperOS OS4.0.1.0 (Android 17), KernelSU, LineageOS 24.0 EXT4 GSI.
This does not boot LineageOS yet (only its boot animation). Do not run the upstream app or `assets/` scripts on this phone.

Run in order with `su -c sh <script>`; each saves a .txt in Download.

| Script | Checks | Result so far |
| --- | --- | --- |
| hl_probe.sh | device info | done |
| hl_binder_test.sh | second binderfs | pass |
| hl_gsi_check.sh | GSI contents and mount | pass after `ksu_file` label |
| hl_prepare_test.sh | rootfs, vendor binds, guest APEX mounts | pass, 0 failures |
| hl_bridge_test.sh | service bridge to host HALs | pass, patched bridge |
| hl_security_test.sh | guest keystore2 and gatekeeperd | pass |
| hl_display_test.sh | screen handover to guest SurfaceFlinger and back | pass: LineageOS animation shown, HyperOS restarted |
| hl_zygote_test.sh | Android 17 zygote class and resource preload | pass: 18595 classes preloaded in 457 ms |
| hl_system_test.sh | guest zygote sockets and first system_server (no screen switch) | pass through `DisplayManagerService`: `propd` (1915 props), `apexservice` (47 APEXes), `ActivityManagerService`, `PowerManagerService` (real Power HAL AIDL), `LightsService`; stopped waiting for `SurfaceFlingerAIDL` (expected without display handover). HyperOS stayed at pid 3392. |
| hl_boot_test.sh | screen handover + guest SurfaceFlinger + zygote + system_server | ready to test (`dry` then `go`) |

Next: run `hl_boot_test.sh` (`dry` first, then `go`) to start guest `SurfaceFlinger` alongside `zygote` and `system_server`, using the same deadman-reboot and cgroup-escape safety wrapper as `hl_display_test.sh`.

```sh
su -c sh /sdcard/Download/hl_boot_test.sh dry
su -c sh /sdcard/Download/hl_boot_test.sh go
```

Mirrored from [`fahadalijaved/OneOS`](https://github.com/fahadalijaved/OneOS) into `hl_system_test.sh` and `hl_boot_test.sh`:
- Hide `/proc/sysrq-trigger` (`mount --bind /dev/null`) in the guest namespace so a guest watchdog can't trigger a host kernel panic.
- `pivot_root` bind-mount fallback (`mount --bind . .`) and `/proc/self/mountinfo` check confirming the old host root is detached.
- Shared `/mnt` with `/mnt/installer` and `/mnt/androidwritable` (`--rbind` + `--make-rslave`), `/data_mirror`, `/data/data` bind, and emulated storage views (`/storage/emulated/0`, `/mnt/user/0/emulated`).
- Pre-created `/data/misc/surfaceflinger` (`1000:1000`, `0700`) for shader cache support.
- `derive_classpath` preview override flags when `ro.build.version.codename != REL`.
- In `hl_boot_test.sh`: stop/start the vendor display composer instead of `ctl.restart` so its `onrestart` trigger doesn't revive HyperOS's `SurfaceFlinger` during handover.

Earlier: `hl_system_test.sh` with `propd` (SELinux-labeled), HAL-only bridge, and `apexservice` booted `system_server` (pid 1526) into `DisplayManagerService`, where it waited on `SurfaceFlingerAIDL` until pre-watchdog fired and crashed on `IServiceManager.getServiceDebugInfo` (`SecurityException: SELinux denied.`). Non-fatal gaps still present: `vold` (timed out after 5 s), `installd` (retrying), and `suspend_control`. HyperOS `system_server` stayed at pid 3392.

All test scripts refuse to run unless the device is Xiaomi 15 (`dada`) with a HyperOS property set; `hl_system_test.sh` also reports whether HyperOS's `system_server` kept the same pid after the test.

Use the `ol_bridge`, `zygote_exec`, and `propd` built by the "Build ol_bridge" workflow (run `51666734133` or newer). `ol_bridge` refuses delete-all calls to Gatekeeper/KeyMint, hides host framework services in `-hal` mode, and answers `android.apex.IApexService` from the GSI's APEX list.
Before starting guest `gatekeeperd`, also create `.coldboot` in its data directory.
