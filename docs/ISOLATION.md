# Isolation design: LineageOS with its own system

Goal: nothing LineageOS does can change HyperOS. The guest shares the
HyperOS kernel, vendor, and hardware HALs, but it gets its own binder
registry, property store, security daemons, and `/data`.

## Target architecture

```
 HyperOS side (host)                         LineageOS side (guest)
 -------------------                         ----------------------
 /dev/binderfs/binder  (host registry)       <private binderfs>  (new binderfs mount)
 host servicemanager                         guest servicemanager (u:r:servicemanager:s0)
 vold, keystore2, gatekeeperd, Weaver   X    guest keystore2/gatekeeperd/credstore (guest /data),
                                             guest vold/netd/suspend/apexservice stubs
 audio/camera/radio/codec HALs <-------->    hb_bridge (HAL allowlist + fd/binder translation)
 /dev/__properties__ (host props)       X    guest property area served by propd
 host /data                             X    persistent guestdata/ directory
 host SurfaceFlinger/zygote             X    guest SurfaceFlinger/bootanimation/zygote
```

`X` means there is no path between the two sides. The only connection is the
bridge, which mirrors hardware services only. Security and framework services
stay on the host and are hidden from the guest.

## Implementation in HyperBoot

1. **Private binder registry.** The session mounts a new binderfs instance at
   `/data/local/tmp/hyperboot/binderfs`, bind-mounts it over
   `/dev/binderfs/{binder,hwbinder,vndbinder}` inside the session namespace,
   and starts the guest `servicemanager` on it.
2. **HAL-only bridge (`hb_bridge`).** In `-hal` mode the bridge:
   - hides host framework, app, and security services from the guest,
   - mirrors host hardware/HAL services into the guest registry,
   - answers `android.apex.IApexService` from the GSI's extracted APEX list,
   - registers guest stub services for `vold`, `netd`, `suspend_control*`,
     `apexservice`, and lock-screen security helpers,
   - refuses destructive delete-all calls to Gatekeeper/KeyMint so guest
     LockSettings cannot wipe host credentials.
3. **Guest security stack.** The GSI's `keystore2`, `gatekeeperd`, and
   `credstore` start inside the guest mount namespace, with their state under
   guest `/data/misc`. `gatekeeperd` gets a `.coldboot` marker before start.
4. **Private property area (`propd`).** `propd` creates the guest's own
   `/dev/__properties__` and property socket, seeding values from the guest's
   `build.prop` files and a filtered snapshot of host properties. `ctl.*` and
   `sys.powerctl` requests are acknowledged and logged, never forwarded.
5. **Persistent guest `/data`.** `/data/local/tmp/hyperboot/guestdata` is
   bind-mounted over the GSI's `/data`. The skeleton creates and labels every
   directory the guest expects (user 0, system, misc, CE/DE rollback, backup,
   tombstones, resource cache, keystore/gatekeeper/credstore, apexdata) inside
   the HyperBoot directory; later sessions reuse it. HyperOS `/data` and
   `/sdcard` are never exposed to the guest or written by the session scripts.
6. **Private guest BPF and exact daemon domains.** Guest `/sys/fs/bpf` is a
   private bpffs; guest netbpfload and platform bpfloader run in the
   `bpfloader` domain and load the LineageOS 24 netd/GPU/platform objects only
   there. keystore2, gatekeeperd and credstore run in their Android UIDs and
   SELinux domains inside the guest chroot.
6. **Mount namespace.** Guest processes run after `pivot_root` into the GSI
   rootfs with `/proc/sysrq-trigger` hidden, private `/metadata`, bind-mounted
   vendor/odm partitions, and tmpfs-backed `/mnt`, `/storage`, and
   `/data_mirror` views.
7. **Display handover.** HyperOS `zygote` and `surfaceflinger` are stopped and
   suppressed while a session is active. The vendor display composer is
   stopped and restarted without triggering HyperOS's SurfaceFlinger restart,
   and guest `surfaceflinger`/`bootanimation` take over.

## Device findings (Xiaomi 15, `dada`, HyperOS OS4.0.1.0 / Android 17)

- A second binderfs instance mounts successfully and the guest
  `servicemanager` starts in `u:r:servicemanager:s0`.
- The GSI has no software KeyMint/Gatekeeper HAL, so guest `keystore2` and
  `gatekeeperd` rely on stubs/forwarding from `hb_bridge` while keeping their
  databases in guest `/data`. Guest `gatekeeperd` needs a `.coldboot` marker.
- `propd` serves the guest property area (~1900 properties seeded); `ctl.*`
  and power requests never reach HyperOS init.
- The GSI's `vold` is replaced by a guest stub; `installd`, `artd`, `idmap2d`,
  and `storaged` run inside the guest namespace.
- `derive_classpath` needs preview override flags when the GSI's
  `ro.build.version.codename` is not `REL` (Android 17 preview GSIs).
- Stopping/starting the vendor composer with `ctl.stop`/`ctl.start` avoids
  its `onrestart` trigger reviving HyperOS SurfaceFlinger during handover.
- Guest SurfaceFlinger, zygote, and `system_server` start successfully with
  the HyperBoot session scripts; the deadman watchdog reboots to HyperOS if
  the guest does not become ready.

## Risks and limits

- The bridge translates binder objects and file descriptors for the mirrored
  HAL interfaces; all calls arrive with the bridge's root identity.
- Hardware that allows only one client (display, fingerprint, modem) still
  relies on the handover sequence in the session scripts.
- Returning to HyperOS tears down guest processes and restarts HyperOS
  `zygote`/`surfaceflinger`. If that fails, HyperBoot reboots the device.
- Every script change must be tested on a real device; none of the isolation
  guarantees can be verified from a PC.
