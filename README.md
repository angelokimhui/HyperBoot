# HyperBoot

Boot a **LineageOS 24.0 (Android 17) EXT4 GSI** on a **Xiaomi 15 (`dada`) running HyperOS** without flashing a second partition and without touching HyperOS's `/data`.

HyperBoot keeps the HyperOS kernel, vendor, and radio in place. It stops HyperOS's framework and SurfaceFlinger just for the session, then runs the GSI's SurfaceFlinger, zygote, and `system_server` inside a private mount namespace with a private binder registry, a private property service, and a HAL-only bridge to the host's hardware services. Guest `/data` lives in its own persistent directory under `/data/local/tmp/hyperboot/guestdata`.

> **Disclaimer**
> This is experimental software that replaces running userspace services for the duration of a session. It can crash, hang, or soft-boot your phone. Keep a backup of anything important and make sure you can run `su` from a computer or recovery if something goes wrong. Use at your own risk. HyperBoot targets **Xiaomi 15 (`dada`) on HyperOS with KernelSU** only.

## Requirements

- Xiaomi 15 (`dada`) running HyperOS with KernelSU root (`su -c` gives uid=0)
- A LineageOS 24.0 EXT4 arm64 GSI image. The app's **Install Image from Download** button uses the newest `*lineage*.img` / `.img.xz` / `.7z` in `/sdcard/Download`. The image used during development is `lineage-24.0-20261210-UNOFFICIAL-EXT4-arm64_buN4.img.xz`.
- Free space on `/data` for the image (~3.1 GB) plus guest data
- The LineageOS 23.2 SourceForge download in the app is a fallback only; local 24.0 images are recommended.

## Using the app

Build and install `out/HyperBoot.apk` (package `com.hyperboot`). On first launch the app:

1. Extracts `hb_env.sh`, `hb_switch.sh`, `hb_return.sh`, `hb_bridge`, `zygote_exec`, `propd`, `hb_hang_kick`, `hb_return_chord`, `hb_bpfuid`, and `7zz` from its assets.
2. Copies them to `/data/local/tmp/hyperboot/` as root and marks the helpers executable.
3. Shows whether the device is the supported target, whether root is active, and whether `system.img` is installed.

Buttons:

- **Install Image from Download** – finds the newest LineageOS image in `/sdcard/Download` and installs it as `/data/local/tmp/hyperboot/system.img` (extracts `.xz` / `.7z` with the bundled `7zz`). Guest `/data` is reset for a fresh first boot.
- **Download & Install** – downloads the option selected below it from MisterZtr's SourceForge releases (LineageOS 23.2 Vanilla or MindTheGapps) and installs it the same way.
- **Switch to LineageOS** – runs `hb_switch.sh go`. HyperOS's screen is handed over to the guest. The first boot can take a few minutes.
- **Return to HyperOS** – runs `hb_return.sh` (useful if a session is still tearing down).

While LineageOS is running, the HyperBoot app is not running (HyperOS's zygote is stopped). Return to HyperOS by:

- pressing **Volume Up + Volume Down** together,
- creating `/data/return_request` inside the guest (inside guest `/data`), or
- simply rebooting the phone (HyperBoot never modifies HyperOS partitions or `/data`).

If the guest does not become ready within 8 minutes, a deadman watchdog reboots back to HyperOS automatically.

## Command line

All scripts are installed under `/data/local/tmp/hyperboot` after the app has been opened once:

```sh
su -c sh /data/local/tmp/hyperboot/hb_switch.sh dry     # mount GSI read-only and report APEXes
su -c sh /data/local/tmp/hyperboot/hb_switch.sh go      # start a LineageOS session
su -c sh /data/local/tmp/hyperboot/hb_switch.sh status  # show session state and image info
su -c sh /data/local/tmp/hyperboot/hb_switch.sh return  # request a return to HyperOS
su -c sh /data/local/tmp/hyperboot/hb_return.sh         # same as "return"
```

`hb_switch.sh go` writes its log and compressed logcat under `/data/local/tmp/hyperboot/` (`hyperboot.log`, `hyperboot.txt`, `hyperboot_logcat.txt.gz`); it does not write to host `/sdcard` or other host data directories.

## Layout

```
/data/local/tmp/hyperboot/
  hb_env.sh, hb_switch.sh, hb_return.sh   session scripts
  hb_bridge, zygote_exec, propd, 7zz      static helpers
  hb_bpfuid, hb_hang_kick, hb_return_chord switching / guest daemon helpers
  system.img                              read-only LineageOS GSI (loop-mounted)
  guestdata/                              persistent isolated guest /data skeleton
  rootfs/                                 transient mount point for the GSI
  binderfs/                               private binderfs instance for the session
  run/                                    per-session APEX list and bridge markers
  session_active, session_ok, return_request, inside.pid, session.pids
  hyperboot.log, bridge.log, propd.log, sm.log, zygote.log, anim.log
```

## How it works

1. **GSI and APEXes.** `system.img` is mounted read-only with a loop device. Every APEX in `/system/apex` and `/system/system_ext/apex` is extracted to a payload image and mounted under the guest `/apex` tmpfs, and `apex-info-list.xml` is generated for the guest.
2. **Persistent isolated guest `/data`.** `guestdata/`, inside the HyperBoot directory, is bind-mounted over the GSI's `/data`; nothing else from host `/data` is exposed and HyperBoot writes no logs or state to host `/sdcard`. The skeleton creates all directories the guest framework, installd, rollback manager, backup manager, ART, keystore, resource cache, and user 0 expect, with their SELinux labels. Later sessions reuse the same guest-only tree.
3. **Private BPF schema.** Guest `/sys` is recursively bind-mounted, then guest `/sys/fs/bpf` is overmounted with a private bpffs. Guest netbpfload (in the `bpfloader` SELinux domain) and the platform bpfloader load the LineageOS 24 netd/GPU/platform BPF objects into that private mount only; HyperOS's host bpffs is never modified. Guest security daemons (keystore2, gatekeeperd, credstore) run chrooted with their own UIDs/GIDs and SELinux domains via `hb_bpfuid`.
4. **Display handover and switching helpers.** Before stopping HyperOS, the volatile `crashrecovery.*` window is cleared (never `persist.*`), `wpa_supplicant` is paused to keep the Wi-Fi association, telephony processes are frozen/moved out of the app cgroup to preserve the cellular PDN, the `/dev/Monitor_Hang` heartbeat helper (`hb_hang_kick`) keeps Xiaomi's `hang_detect` from rebooting during the takeover, and the native evdev return chord (`hb_return_chord`) is armed. HyperOS `zygote` and `surfaceflinger` are then stopped and kept stopped, and the vendor composer is restarted without reviving HyperOS's SurfaceFlinger. Guest `surfaceflinger` and `bootanimation` take over the display.
5. **Private binder registry.** A fresh binderfs instance is mounted and bind-mounted over `/dev/binderfs/{binder,hwbinder,vndbinder}` inside the session namespace. A guest `servicemanager` runs in `u:r:servicemanager:s0`.
6. **HAL-only bridge.** `hb_bridge` mirrors only hardware/HAL services from HyperOS's registry into the guest registry and registers small guest stubs for `vold`, `netd`, `suspend_control`, `apexservice`, media/audio, and security services. Host framework and security services are hidden from the guest; the bridge refuses destructive calls to Gatekeeper/KeyMint.
7. **Guest property service.** `propd` creates a private property area for the guest, seeding it from the guest's `build.prop` files and a filtered snapshot of host properties.
8. **Guest framework.** `derive_classpath` produces `BOOTCLASSPATH`, guest `keystore2`, `gatekeeperd`, and `credstore` start, then `surfaceflinger`, `bootanimation`, and `zygote_exec` start `zygote`/`system_server` inside a pivot-rooted namespace. `installd`, `artd`, `idmap2d`, and `storaged` are launched there.
9. **Return.** The guest processes are killed, mounts and loop devices are torn down, and HyperOS is restarted in the order validated by HyperLinux: composer, SurfaceFlinger, zygote's `onrestart` services (`netd`, `wificond`, `ipacm`, media, camera), a second volatile `crashrecovery.*` reset, then `zygote`. Paused `wpa_supplicant` and frozen telephony processes are released and the hang-kick helper stops. There is no artificial cooldown between switches; the volatile RescueParty counter is reset every time instead.

## Repository layout

| Path | What it is |
| --- | --- |
| `src/com/hyperboot/MainActivity.java`, `res/`, `AndroidManifest.xml` | Android app (`com.hyperboot`) |
| `assets/hb_env.sh`, `assets/hb_switch.sh`, `assets/hb_return.sh` | HyperBoot session scripts installed to `/data/local/tmp/hyperboot` |
| `assets/hb_bridge`, `assets/zygote_exec`, `assets/propd` | Static aarch64 helpers (sources in `native/`) |
| `assets/hb_hang_kick`, `assets/hb_return_chord` | Host-side hang_detect heartbeat and evdev return-chord helpers (sources in `native/`) |
| `assets/hb_bpfuid` | Chroot/SELinux-domain/UID/capability exec helper for guest daemons and bpfloader (source `native/hb_bpfuid.c`) |
| `assets/7zz` | ARM64 7-Zip used to unpack `.xz` / `.7z` GSI archives on device |
| `native/hb_bridge/hb_bridge.c` | Binder bridge between HyperOS and the guest |
| `native/propd.c`, `native/zygote_exec.c` | Guest property service and zygote launcher |
| `native/build_native.sh`, `.github/workflows/hyperboot-bridge.yml` | Build the static helpers with the Android NDK / CI |
| `xiaomi/` | Device probe and test scripts used to validate the HyperOS port |
| `docs/ISOLATION.md` | Isolation design notes and findings |
| `build_apk.sh` | Builds and signs `out/HyperBoot.apk` |

## Building

Set `ANDROID_SDK_ROOT` (or `ANDROID_HOME`) to your Android SDK directory, install JDK 17, Android SDK build-tools 34.0.0, and the android-34 platform, then run `./build_apk.sh`. The script writes the APK to `out/HyperBoot.apk` and creates a development keystore on first use. You can override `BUILD_TOOLS_VERSION`, `ANDROID_PLATFORM`, and `OUT_APK`; set `KEYSTORE`, `KEYSTORE_PASS`, `KEY_ALIAS`, and `KEY_PASS` to sign with your own keystore.

To rebuild the native helpers, set `ANDROID_NDK_HOME` and run `bash native/build_native.sh`.

## Credits

- Binder-bridge, private-namespace, and guest-prop concepts adapted from [OneOS](https://github.com/fahadalijaved/OneOS) (Apache-2.0).
- Xiaomi 15 port and HyperBoot integration by the HyperBoot contributors.
- Switching helpers and restart/RescueParty-guard flow imported from [HyperLinux](https://github.com/angelokimhui/HyperLinux); cross-referenced with the [xiaomi-dada](https://github.com/xiaomi-dada) device/common trees.
- LineageOS GSI 23.2 builds by MisterZtr; LineageOS and Android are trademarks of their respective owners.

## License

HyperBoot is licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for attributions.
