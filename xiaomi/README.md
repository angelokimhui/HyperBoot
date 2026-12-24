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
| hl_system_test.sh | guest zygote sockets and first system_server | zygote forks system_server; child now gets past fd allowlist, fixed missing `/mnt/user` for storage mount, ready to test |

Next: run `hl_system_test.sh` with the new `propd` binary (from the "Build ol_bridge" workflow) in Download. The first system_server that got past `/mnt/user` ran Java code and stopped at its first property write (`sys.system_server.start_count`): the guest had no property service. `native/propd.c` now gives it a private property area and service, seeded from the guest's build.prop files and a filtered copy of HyperOS's properties.

Earlier: Diagnostic `hl_pivot_diag.sh` showed `/proc/self/fd` reports `/apex/com.android.art/javalib/core-oj.jar` correctly after `pivot_root` and `umount -l /mnt`. The `/javalib/core-oj.jar` abort came from Zygote's `UnmountStorageOnInit()` calling `unshare(CLONE_NEWNS)` after boot jars were opened: the helper namespace had only zygote in it, so it was freed and its mounts detached. The launcher shell now stays alive in that namespace (`zygote_exec & wait`). The first system_server then aborted in child specialization because the guest rootfs had no writable `/mnt/user`; the launcher now mounts a fresh tmpfs on `/mnt` and creates `/mnt/user`. Last run: HyperOS `system_server` stayed at pid 3392. The GSI has no software KeyMint/Gatekeeper HAL.

All test scripts refuse to run unless the device is Xiaomi 15 (`dada`) with a HyperOS property set; `hl_system_test.sh` also reports whether HyperOS's `system_server` kept the same pid after the test.

Use the `ol_bridge` and `zygote_exec` built by the "Build ol_bridge" workflow. `ol_bridge` refuses delete-all calls to Gatekeeper/KeyMint; `zygote_exec` creates the guest zygote sockets and starts zygote with `--start-system-server`.
Before starting guest `gatekeeperd`, also create `.coldboot` in its data directory.
