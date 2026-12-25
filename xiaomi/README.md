# Xiaomi 15 (`dada`) port and HyperBoot tests

Target: Xiaomi 15 (`dada`), HyperOS OS4.0.1.0 (Android 17), KernelSU, LineageOS 24.0 EXT4 GSI.

The production path is the HyperBoot app (`com.hyperboot`), which stages everything under `/data/local/tmp/hyperboot` and runs `hb_switch.sh` / `hb_return.sh`. The scripts here are the device probes and staged tests that validated the port. They are not installed by the app.

Run each test with `su -c sh /sdcard/Download/<script>`; each saves a `.txt` in `/sdcard/Download`.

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
| hl_system_test.sh | guest zygote sockets and first system_server (no screen switch) | pass through `DisplayManagerService`; stopped waiting for `SurfaceFlingerAIDL` (expected without display handover). HyperOS stayed at pid 3392. |
| hl_boot_test.sh | screen handover + guest SurfaceFlinger + zygote + system_server | ready to test (`dry` then `go`) |

The test scripts expect `hb_bridge`, `zygote_exec`, and `propd` in `/sdcard/Download`. They are also bundled in `assets/` (built by the "Build HyperBoot native helpers" workflow / `native/build_native.sh`).

The session setup in `hl_system_test.sh` and `hl_boot_test.sh` was ported into `assets/hb_switch.sh`:

- Hide `/proc/sysrq-trigger` (`mount --bind /dev/null`) in the guest namespace so a guest watchdog can't trigger a host kernel panic.
- `pivot_root` bind-mount fallback (`mount --bind . .`) and `/proc/self/mountinfo` check confirming the old host root is detached.
- Shared `/mnt` with `/mnt/installer` and `/mnt/androidwritable` (`--rbind` + `--make-rslave`), `/data_mirror`, `/data/data` bind, and emulated storage views (`/storage/emulated/0`, `/mnt/user/0/emulated`).
- Pre-created `/data/misc/surfaceflinger` (`1000:1000`, `0700`) for shader cache support.
- `derive_classpath` preview override flags when `ro.build.version.codename != REL`.
- Stop/start the vendor display composer instead of `ctl.restart` so its `onrestart` trigger doesn't revive HyperOS's SurfaceFlinger during handover.

`hb_bridge` refuses delete-all calls to Gatekeeper/KeyMint, hides host framework services in `-hal` mode, and answers `android.apex.IApexService` from the GSI's APEX list. Before starting guest `gatekeeperd`, create `.coldboot` in its data directory.

All test scripts refuse to run unless the device is Xiaomi 15 (`dada`) with a HyperOS property set; `hl_system_test.sh` also reports whether HyperOS's `system_server` kept the same pid after the test.
