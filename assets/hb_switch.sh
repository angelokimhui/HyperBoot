#!/system/bin/sh
# HyperBoot userspace switch for Xiaomi 15 (dada) on HyperOS.
#
# Runs LineageOS from a GSI image under /data/local/tmp/hyperboot while the
# HyperOS kernel, vendor and radio stay in place. HyperOS's zygote and
# SurfaceFlinger stop for the session; guest SurfaceFlinger, zygote and
# system_server take over the display inside a private mount namespace.
#
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh dry
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh backend
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh go
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh status
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh return
#
# While LineageOS is running, return to HyperOS by pressing Volume Up + Volume
# Down together, by creating /data/return_request inside the guest, or simply
# by rebooting. HyperBoot never modifies HyperOS partitions or /data.
HB_W=/data/local/tmp/hyperboot
[ -f "$HB_W/hb_env.sh" ] || {
    echo "HyperBoot is not staged in $HB_W (open the HyperBoot app once)."
    exit 1
}
. "$HB_W/hb_env.sh"
BB=$(hb_find_busybox) || { echo "Missing busybox (KernelSU expected)"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }

require_files() {
    [ -f "$HB_SYSTEM_IMG" ] || { echo "Missing $HB_SYSTEM_IMG (install LineageOS 24.0 first)"; return 1; }
    for f in hb_bridge zygote_exec propd hb_bpfuid; do
        [ -x "$HB_W/$f" ] || { echo "Missing executable $HB_W/$f"; return 1; }
    done
    for m in REFUSED android.hardware.biometrics. HAL-only IApexService android.os.IVold android.net.INetd '(netd stub)' '(dnsresolver stub)' '(audio stub)'; do
        grep -qa "$m" "$HB_W/hb_bridge" || { echo "Old hb_bridge: install the newest build"; return 1; }
    done
    return 0
}

case "$1" in
dry|backend|go|return|status|bpfprobe)
    hb_check_target || exit 1
    if [ "$1" = dry ] || [ "$1" = backend ] || [ "$1" = go ] || [ "$1" = bpfprobe ]; then
        require_files || exit 1
    fi
    case "$1" in
    bpfprobe)
        rm -f "$HB_LOG"
        "$BB" unshare -m --propagation private "$BB" sh "$HB_W/hb_switch.sh" --inside bpfprobe > "$HB_LOG" 2>&1
        rc=$?
        cat "$HB_LOG"
        exit $rc
        ;;
    dry|backend)
        if [ "$1" = backend ] && [ -f "$HB_SESSION" ]; then
            echo "A HyperBoot session is already active. Return to HyperOS first."
            exit 1
        fi
        rm -f "$HB_LOG"
        "$BB" unshare -m --propagation private "$BB" sh "$HB_W/hb_switch.sh" --inside "$1" > "$HB_LOG" 2>&1
        rc=$?
        [ "$1" = backend ] && rm -f "$HB_PIDS"
        cat "$HB_LOG"
        exit $rc
        ;;
    go)
        if [ -f "$HB_SESSION" ]; then
            echo "A HyperBoot session is already active. Return to HyperOS first."
            exit 1
        fi
        hb_cleanup_stale_switching
        echo "Target: Xiaomi 15 ($HB_DEVICE), HyperOS $HB_HYPER. Starting HyperBoot."
        echo "Press Volume Up + Volume Down together to return to HyperOS (or reboot)."
        "$BB" setsid "$BB" sh "$HB_W/hb_switch.sh" --detached </dev/null > "$HB_LOG" 2>&1 &
        echo "Switch daemon started. HyperOS's screen will be handed over now."
        exit 0
        ;;
    status)
        echo "device: ${HB_DEVICE:-unknown}"
        echo "hyperos: ${HB_HYPER:-unknown}"
        if [ -f "$HB_SESSION" ]; then echo "session: active"; else echo "session: inactive"; fi
        if [ -f "$HB_OK" ]; then echo "guest ready: yes"; else echo "guest ready: no"; fi
        if [ -f "$HB_SYSTEM_IMG" ]; then ls -lh "$HB_SYSTEM_IMG"; else echo "system.img: missing"; fi
        [ -f "$HB_SEXT_IMG" ] && ls -lh "$HB_SEXT_IMG" || echo "system_ext.img: none (GSI layout)"
        [ -f "$HB_PRODUCT_IMG" ] && ls -lh "$HB_PRODUCT_IMG" || echo "product.img: none (GSI layout)"
        [ -d "$HB_OVL" ] && echo "device overlays: $(ls "$HB_OVL"/*.apk 2>/dev/null | wc -l)"
        [ -f "$HB_W/bridge.log" ] && tail -n 5 "$HB_W/bridge.log"
        exit 0
        ;;
    return)
        if [ ! -f "$HB_SESSION" ]; then
            echo "No active HyperBoot session."
            if ! pidof system_server >/dev/null 2>&1; then
                hb_start_host_ui
                hb_wake_unlock
            fi
            exit 0
        fi
        echo "Requesting return to HyperOS..."
        : > "$HB_REQUEST"
        i=0
        while [ $i -lt 240 ] && [ -f "$HB_SESSION" ]; do sleep 0.5; i=$((i+1)); done
        if [ -f "$HB_SESSION" ]; then
            echo "Return request timed out; asking the session to restore..."
            ip=$(cat "$HB_PID" 2>/dev/null)
            [ -n "$ip" ] && kill -TERM "$ip" 2>/dev/null
            i=0
            while [ $i -lt 60 ] && [ -f "$HB_SESSION" ]; do sleep 0.5; i=$((i+1)); done
        fi
        if [ -f "$HB_SESSION" ]; then
            echo "Forcing guest teardown and restarting HyperOS UI..."
            hb_kill_guest_pids
            rm -f "$HB_SESSION" "$HB_OK" "$HB_REQUEST" "$HB_W/host_restored"
            if ! hb_host_ui_started; then
                hb_start_host_ui
            fi
            hb_wake_unlock
        fi
        i=0
        while [ $i -lt 45 ]; do
            sleep 2; i=$((i+1))
            if pidof system_server >/dev/null 2>&1 && timeout 3 service check activity 2>/dev/null | grep -q ': found'; then
                echo "HyperOS is back."
                exit 0
            fi
        done
        echo "HyperOS did not come back; rebooting to restore it."
        sync
        reboot
        exit 0
        ;;
    esac
    ;;
--detached)
    # Leave the app's cgroup so stopping the HyperOS framework cannot kill us.
    echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null
    sleep 3
    rm -f "$HB_OK" "$HB_REQUEST" "$HB_PID" "$HB_PIDS" "$HB_W/key_up" "$HB_W/key_down"
    rm -f "$HB_W/host_restored"
    rm -f "$HB_GD/return_request" "$HB_GD/request_return" 2>/dev/null
    touch "$HB_SESSION"
    # Last-resort net for a hung handover: reboot to HyperOS if the guest does
    # not become ready within 8 minutes. Once session_ok exists the watchdog
    # exits and the session may stay up for as long as the user wants.
    (
        i=0
        while [ $i -lt 96 ]; do
            sleep 5
            [ -f "$HB_OK" ] && exit 0
            [ -f "$HB_SESSION" ] || exit 0
            i=$((i+1))
        done
        if [ -f "$HB_SESSION" ] && [ ! -f "$HB_OK" ]; then
            echo "$(date +%T) deadman: guest not ready after 8 minutes; rebooting to HyperOS"
            sync
            reboot
            sleep 30
            echo b > /proc/sysrq-trigger
        fi
    ) &
    WDPID=$!
    "$BB" unshare -m --propagation private "$BB" sh "$HB_W/hb_switch.sh" --inside go
    # Backstop in case the inner script exited before restoring HyperOS. If
    # inner restore already restarted the host UI, do not restart it twice.
    if [ ! -f "$HB_W/host_restored" ] && ! hb_host_ui_started; then
        hb_start_host_ui
        hb_wake_unlock
    fi
    i=0
    host_ok=0
    while [ $i -lt 60 ]; do
        sleep 2; i=$((i+1))
        if pidof system_server >/dev/null 2>&1 && timeout 3 service check activity 2>/dev/null | grep -q ': found'; then
            host_ok=1
            break
        fi
    done
    kill "$WDPID" 2>/dev/null
    rm -f "$HB_SESSION" "$HB_OK" "$HB_REQUEST" "$HB_PID" "$HB_PIDS" "$HB_W/host_restored"
    if [ "$host_ok" = 1 ]; then
        echo "RESULT: HyperOS restored"
        sleep 8
        # Shared storage comes back some time after the UI; wait until it is writable.
        i=0
        while [ $i -lt 60 ] && ! cp -f "$HB_LOG" "$HB_OUT" 2>/dev/null; do sleep 2; i=$((i+1)); done
        cat "$HB_W/full_logcat.txt.2" "$HB_W/full_logcat.txt.1" "$HB_W/full_logcat.txt" 2>/dev/null |
            "$BB" gzip > "$HB_W/hyperboot_logcat.txt.gz"
        exit 0
    fi
    echo "RESULT: HyperOS did not restart; rebooting"
    sleep 3
    sync
    reboot
    sleep 30
    echo b > /proc/sysrq-trigger
    exit 0
    ;;
--inside)
    MODE=$2
    ;;
*)
    echo "Usage: su -c sh $0 dry|backend|go|return|status"
    exit 1
    ;;
esac

BR= SM= SF= AN= ZY= SS= KS= GK= CS= PD= HOLD= STOPPED= KW_PIDS= ZW= LC= HK= CH= CH_RESTARTS=0 HB_CGROUP=
killtree() { hb_kill_tree "$1"; }
record_pids() {
    : > "$HB_PIDS"
    for p in $ZY $SS $SF $AN $KS $GK $CS $PD $SM $BR $LC $HK $CH; do
        case "$p" in ''|*[!0-9]*) continue ;; esac
        echo "$p" >> "$HB_PIDS"
    done
}

# Xiaomi hang_detect heartbeat: repeat HyperOS system_server's
# /dev/Monitor_Hang ioctl while its framework is stopped, otherwise the kernel
# reboots about 120s into a session. Purely volatile userspace heartbeat.
start_hangkick() {
    if [ ! -x "$HB_HANKKICK" ]; then
        echo "hangkick: warning: $HB_HANKKICK missing (hang_detect may reboot after ~120s)"
        return 0
    fi
    "$HB_HANKKICK" > "$HB_W/hangkick.log" 2>&1 &
    HK=$!
    printf '%s\n' "$HK" > "$HB_HANKKICK_PID" 2>/dev/null || true
    echo "hangkick: started pid=$HK (kicking /dev/Monitor_Hang every 20s)"
}

stop_hangkick() {
    if [ -n "$HK" ]; then
        kill -TERM "$HK" 2>/dev/null || true
        wait "$HK" 2>/dev/null || true
        HK=
    fi
    rm -f "$HB_HANKKICK_PID" 2>/dev/null || true
}

# Fallback Volume Up + Volume Down return monitor when the native chord helper
# is unavailable.
start_key_watch() {
    rm -f "$HB_W/key_up" "$HB_W/key_down"
    KW_PIDS=
    n=0
    for ev in /dev/input/event*; do
        [ -e "$ev" ] || continue
        info=$(timeout 2 getevent -lp "$ev" 2>/dev/null)
        case "$info" in *KEY_VOLUMEUP*|*KEY_VOLUMEDOWN*) ;; *) continue ;; esac
        case "$info" in *Earphones*|*Jack*) continue ;; esac
        (
            getevent -l "$ev" 2>/dev/null | while IFS= read -r line; do
                last=${line##* }
                case "$line" in
                    *KEY_VOLUMEUP*)
                        [ "$last" = DOWN ] && : > "$HB_W/key_up" || rm -f "$HB_W/key_up" ;;
                    *KEY_VOLUMEDOWN*)
                        [ "$last" = DOWN ] && : > "$HB_W/key_down" || rm -f "$HB_W/key_down" ;;
                esac
            done
        ) &
        KW_PIDS="$KW_PIDS $!"
        n=$((n+1))
    done
    (
        while [ -f "$HB_SESSION" ]; do
            if [ -f "$HB_W/key_up" ] && [ -f "$HB_W/key_down" ]; then
                : > "$HB_REQUEST"
                break
            fi
            sleep 0.2
        done
    ) &
    KW_PIDS="$KW_PIDS $!"
    echo "volume-key return watcher: $n input device(s)"
}

# Native evdev return chord (Volume Up + Volume Down held together), imported
# from HyperLinux. Armed before HyperOS stops so it is live immediately.
start_return_chord() {
    rm -f "$HB_REQUEST" "$HB_GD/return_request" "$HB_GD/request_return" 2>/dev/null || true
    if [ -x "$HB_CHORD" ]; then
        "$HB_CHORD" "$HB_REQUEST" "${HB_CHORD_MS:-1000}" > "$HB_W/chord.log" 2>&1 &
        CH=$!
        printf '%s\n' "$CH" > "$HB_CHORD_PID" 2>/dev/null || true
        echo "return chord monitor: pid $CH (hold Volume Up + Volume Down)"
        return 0
    fi
    echo "warning: $HB_CHORD missing; falling back to getevent chord monitor"
    start_key_watch
}

restart_chord_if_needed() {
    [ "$MODE" = go ] || return 0
    [ -n "$CH" ] || return 0
    kill -0 "$CH" 2>/dev/null && return 0
    CH=
    [ "$CH_RESTARTS" -lt 5 ] || return 0
    CH_RESTARTS=$((CH_RESTARTS + 1))
    echo "chord: monitor exited; restarting ($CH_RESTARTS/5)"
    start_return_chord
    record_pids
}

stop_chord() {
    for p in $KW_PIDS; do killtree "$p"; done
    KW_PIDS=
    if [ -n "$CH" ]; then
        killtree "$CH"
        wait "$CH" 2>/dev/null || true
        CH=
    fi
    rm -f "$HB_CHORD_PID" "$HB_W/key_up" "$HB_W/key_down" 2>/dev/null || true
}

restore() {
    stop_chord
    [ -n "$LC" ] && kill "$LC" 2>/dev/null
    LC=
    [ -n "$ZW" ] && kill "$ZW" 2>/dev/null
    ZW=
    [ -n "$ZY" ] && killtree "$ZY"
    [ -n "$SS" ] && kill -9 "$SS" 2>/dev/null
    for p in $AN $SF $CS $GK $KS $PD $SM $BR; do
        [ -n "$p" ] && kill -9 "$p" 2>/dev/null
    done
    ZY= SS= AN= SF= CS= GK= KS= PD= SM= BR=
    if [ -n "$STOPPED" ]; then
        STOPPED=
        [ -n "$HOLD" ] && kill "$HOLD" 2>/dev/null
        HOLD=
        hb_start_host_ui
        hb_wake_unlock
        touch "$HB_W/host_restored"
        echo "$(date +%T) HyperOS display and framework restarted"
    fi
    stop_hangkick
    rm -f "$HB_W/key_up" "$HB_W/key_down"
}
finish() {
    restore
    sleep 1
    umount -l "$HB_R/sys/fs/bpf" 2>/dev/null
    umount -l "$HB_R/sys/fs/cgroup" 2>/dev/null
    umount -l "$HB_R/sys" 2>/dev/null
    umount -l "$HB_R/data" 2>/dev/null
    umount -l "$HB_R/apex" 2>/dev/null
    umount -l "$HB_R/metadata" 2>/dev/null
    umount -l "$HB_R/product/overlay" 2>/dev/null
    umount -l "$HB_R/product" 2>/dev/null
    umount -l "$HB_R/system_ext" 2>/dev/null
    umount -l "$HB_R" 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l "/dev/binderfs/$d" 2>/dev/null; done
    umount -l "$HB_P" 2>/dev/null
    umount -l "$HB_W/host_binder" 2>/dev/null
    rm -f "$HB_W/host_binder"
    if [ -n "$HB_CGROUP" ] && [ -d "$HB_CGROUP" ]; then
        _try=0
        while [ "$_try" -lt 10 ] && [ -d "$HB_CGROUP" ]; do
            "$BB" find "$HB_CGROUP" -depth -type d 2>/dev/null | while IFS= read -r d; do
                rmdir "$d" 2>/dev/null || true
            done
            [ -d "$HB_CGROUP" ] || break
            sleep 0.5; _try=$((_try + 1))
        done
    fi
    rm -rf "$HB_RUN"
    rm -f "$HB_PID"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP
die() { echo "RESULT: $1"; exit 1; }
[ "$MODE" = dry ] || [ "$MODE" = backend ] || [ "$MODE" = go ] || [ "$MODE" = bpfprobe ] || die "unknown inside mode"
if [ "$MODE" = go ]; then echo $$ > "$HB_PID"; fi
echo "script: HyperBoot switch ($MODE)"

# 1. Mount the guest system read-only and expose its APEX modules.
# A GSI carries everything in one system.img (with product/system_ext flattened
# under /system). A device-tree ROM has separate system_ext.img and product.img
# next to system.img; mount those at the guest root when present.
mount_guest_img() {
    mount -t ext4 -o ro,loop "$1" "$2" 2>/dev/null ||
        mount -t erofs -o ro,loop "$1" "$2"
}
rm -rf "$HB_RUN"
mkdir -p "$HB_R" "$HB_P" "$HB_RUN/payload" "$HB_RUN/capex"
chcon u:object_r:ksu_file:s0 "$HB_SYSTEM_IMG" 2>/dev/null || true
mount_guest_img "$HB_SYSTEM_IMG" "$HB_R" || die "rootfs mount failed"
if [ -f "$HB_SEXT_IMG" ]; then
    chcon u:object_r:ksu_file:s0 "$HB_SEXT_IMG" 2>/dev/null || true
    mkdir -p "$HB_R/system_ext"
    mount_guest_img "$HB_SEXT_IMG" "$HB_R/system_ext" || die "system_ext mount failed"
    echo "guest system_ext: mounted"
fi
if [ -f "$HB_PRODUCT_IMG" ]; then
    chcon u:object_r:ksu_file:s0 "$HB_PRODUCT_IMG" 2>/dev/null || true
    mkdir -p "$HB_R/product"
    mount_guest_img "$HB_PRODUCT_IMG" "$HB_R/product" || die "product mount failed"
    echo "guest product: mounted"
fi
# Device-tree ROM overlays are installed to /vendor/overlay in the ROM, which
# stays stock here. Stage every one of them (device, common framework, Settings,
# SystemUI, Nfc, SecureElement, Tethering, Wifi) over the guest's /product/overlay.
if [ -d "$HB_OVL" ] && ls "$HB_OVL"/*.apk >/dev/null 2>&1 && [ -d "$HB_R/product/overlay" ]; then
    mkdir -p "$HB_RUN/overlay"
    cp -a "$HB_R/product/overlay/." "$HB_RUN/overlay/" 2>/dev/null
    cp -f "$HB_OVL"/*.apk "$HB_RUN/overlay/"
    chcon -R u:object_r:system_file:s0 "$HB_RUN/overlay" 2>/dev/null || true
    mount --bind "$HB_RUN/overlay" "$HB_R/product/overlay" || die "product overlay mount failed"
    echo "guest ROM vendor overlays: $(ls "$HB_OVL"/*.apk 2>/dev/null | wc -l) staged in /product/overlay"
fi
mount -t tmpfs tmpfs "$HB_R/apex" || die "guest /apex mount failed"
rm -rf "$HB_RUN/capex"; mkdir -p "$HB_RUN/capex"
# Never follow /system/system_ext or /system/product when they are absolute
# symlinks: from the host mount namespace those resolve into HyperOS's
# /system_ext and /product, not the guest images. Only add flattened paths
# that are real directories inside the system image (GSI layout).
APEX_DIRS="$HB_R/system/apex $HB_R/system_ext/apex $HB_R/product/apex"
for d in "$HB_R/system/system_ext" "$HB_R/system/product"; do
    [ -L "$d" ] && continue
    [ -d "$d/apex" ] && APEX_DIRS="$APEX_DIRS $d/apex"
done
for dir in $APEX_DIRS; do
    for f in "$dir"/*; do
        [ -f "$f" ] || continue
        len=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -tu1 -j1 -N1 | tr -d ' ')
        n=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" dd bs=1 skip=2 count=${len:-0} 2>/dev/null)
        [ -n "$n" ] || { echo "FAIL: no module name in ${f##*/}"; continue; }
        img=$HB_RUN/payload/$n.img
        pre=${f#$HB_R}
        case "$f" in
            *.capex) "$BB" unzip -p "$f" original_apex > "$HB_RUN/capex/$n.apex" && "$BB" unzip -p "$HB_RUN/capex/$n.apex" apex_payload.img > "$img"
                path=/data/apex/decompressed/$n.apex ;;
            *) "$BB" unzip -p "$f" apex_payload.img > "$img"
                path=$pre ;;
        esac
        ver=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -v -tu1 | tr -s ' \n' '\n' | "$BB" awk 'NF{b[++c]=$1} END{i=3+b[2]; v=0; m=1; if(b[i]==16){do{i++; v+=(b[i]%128)*m; m*=128}while(b[i]>=128)} printf "%.0f", v}')
        echo "$n|$path|${ver:-0}|$pre" >> "$HB_RUN/apex.list"
        chcon u:object_r:ksu_file:s0 "$img" 2>/dev/null || true
        mkdir -p "$HB_R/apex/$n"
        mount -o ro,loop "$img" "$HB_R/apex/$n" || echo "FAIL: apex $n"
    done
done

COMPOSER_SVC=""
for c in vendor.qti.hardware.display.composer vendor.hwcomposer-3; do
    [ -n "$(getprop init.svc.$c)" ] && { COMPOSER_SVC=$c; break; }
done
[ -n "$COMPOSER_SVC" ] || COMPOSER_SVC=$(getprop | "$BB" sed -n 's/^\[init\.svc\.\([^]]*\)\]: \[running\]$/\1/p' | "$BB" grep -m1 -E 'hwcomposer|display\.composer|graphics\.composer')
echo "composer service: ${COMPOSER_SVC:-none found}"

if [ "$MODE" = dry ]; then
    echo "guest apexes: $(wc -l < "$HB_RUN/apex.list")"
    echo "RESULT: dry run ok"
    exit 0
fi

# 2. Mount the persistent guest data directory, separate from HyperOS's /data.
mkdir -p "$HB_GD" || die "cannot create guest data directory"
mount --bind "$HB_GD" "$HB_R/data" || die "guest data mount failed"
fresh_data=0
[ -f "$HB_R/data/.hb_initialized" ] || fresh_data=1
mkdir -p "$HB_R/data/apex/decompressed" "$HB_R/data/apex/active" \
    "$HB_R/data/dalvik-cache/arm64" "$HB_R/data/system/users/0" \
    "$HB_R/data/system_de/0" "$HB_R/data/system_ce/0" "$HB_R/data/user/0" "$HB_R/data/user_de/0" \
    "$HB_R/data/misc/user/0" "$HB_R/data/misc_de/0" "$HB_R/data/misc_ce/0" \
    "$HB_R/data/misc/profiles/cur/0" "$HB_R/data/misc/profiles/ref/0" \
    "$HB_R/data/misc/keystore" "$HB_R/data/misc/gatekeeper" "$HB_R/data/misc/credstore" \
    "$HB_R/data/misc/bluedroid" "$HB_R/data/misc/bluetooth" \
    "$HB_R/data/misc/surfaceflinger" "$HB_R/data/misc/installd" "$HB_R/data/misc/profman" \
    "$HB_R/data/misc/adb" "$HB_R/data/misc/user_uid" "$HB_R/data/misc/vold" \
    "$HB_R/data/misc/recovery" "$HB_R/data/misc/update_engine" \
    "$HB_R/data/media/obb" "$HB_R/data/app-private" "$HB_R/data/app-ephemeral" "$HB_R/data/app-asec" \
    "$HB_R/data/app-staging" "$HB_R/data/app-lib" "$HB_R/data/app-metadata" \
    "$HB_R/data/misc_ce/0/storaged" "$HB_R/data/misc_de/0/storaged" "$HB_R/data/misc/storaged" \
    "$HB_R/data/misc_ce/0/rollback" "$HB_R/data/misc_de/0/rollback" \
    "$HB_R/data/anr" "$HB_R/data/app" "$HB_R/data/data" "$HB_R/data/local/tmp" \
    "$HB_R/data/media/0/Android/data" "$HB_R/data/media/0/Download" \
    "$HB_R/data/resource-cache" "$HB_R/data/rollback" "$HB_R/data/rollback-history" \
    "$HB_R/data/rollback-observer" "$HB_R/data/incremental" "$HB_R/data/backup" \
    "$HB_R/data/tombstones" "$HB_R/data/server_configurable_flags" \
    "$HB_R/data/property" "$HB_R/data/cache" "$HB_R/data/drm" || die "cannot create guest /data skeleton"
if [ "$fresh_data" = 1 ]; then
    "$BB" chcon -R u:object_r:system_data_file:s0 "$HB_R/data" 2>/dev/null || true
    chmod 0771 "$HB_R/data"
    chmod -R 777 "$HB_R/data/user" "$HB_R/data/user_de" "$HB_R/data/misc" "$HB_R/data/misc_de" "$HB_R/data/misc_ce" \
        "$HB_R/data/system" "$HB_R/data/system_de" "$HB_R/data/system_ce" "$HB_R/data/anr" "$HB_R/data/data" \
        "$HB_R/data/local/tmp" "$HB_R/data/app" "$HB_R/data/media" "$HB_R/data/resource-cache" 2>/dev/null || true
    chown -R 1000:1000 "$HB_R/data/system" "$HB_R/data/system_de" "$HB_R/data/system_ce" \
        "$HB_R/data/user" "$HB_R/data/user_de" "$HB_R/data/misc" "$HB_R/data/misc_de" "$HB_R/data/misc_ce" 2>/dev/null || true
    chown -R 1023:1023 "$HB_R/data/media" 2>/dev/null || true
    touch "$HB_R/data/.hb_initialized"
    echo "guest /data initialized"
else
    echo "guest /data reused"
fi
chown 1000:1000 "$HB_R/data/misc/surfaceflinger" 2>/dev/null || true
chmod 0700 "$HB_R/data/misc/surfaceflinger" 2>/dev/null || true
mkdir -p "$HB_R/data/misc/adb" 2>/dev/null || true
chown 1000:2000 "$HB_R/data/misc/adb" 2>/dev/null || true
chmod 2750 "$HB_R/data/misc/adb" 2>/dev/null || true
"$BB" chcon -R u:object_r:adb_keys_file:s0 "$HB_R/data/misc/adb" 2>/dev/null || true
touch "$HB_R/data/misc/gatekeeper/.coldboot" 2>/dev/null || true
# WebView writes its shared relocation file here (shared_relro user).
mkdir -p "$HB_R/data/misc/shared_relro" 2>/dev/null || true
chown 1037:1037 "$HB_R/data/misc/shared_relro" 2>/dev/null || true
chmod 0771 "$HB_R/data/misc/shared_relro" 2>/dev/null || true
"$BB" chcon -R u:object_r:shared_relro_file:s0 "$HB_R/data/misc/shared_relro" 2>/dev/null || true
# Android-owned data directories that init/installd expect to exist on a real
# device; keep all of them inside guestdata under the HyperBoot directory.
chown 1000:1000 "$HB_R/data/backup" 2>/dev/null || true
chmod 0700 "$HB_R/data/backup" 2>/dev/null || true
chcon u:object_r:backup_data_file:s0 "$HB_R/data/backup" 2>/dev/null || true
chown 1000:1000 "$HB_R/data/tombstones" 2>/dev/null || true
chmod 0775 "$HB_R/data/tombstones" 2>/dev/null || true
chcon u:object_r:tombstone_data_file:s0 "$HB_R/data/tombstones" 2>/dev/null || true
for d in "$HB_R/data/rollback" "$HB_R/data/rollback-history" "$HB_R/data/rollback-observer"; do
    chown 1000:1000 "$d" 2>/dev/null || true
    chmod 0700 "$d" 2>/dev/null || true
    chcon u:object_r:system_data_file:s0 "$d" 2>/dev/null || true
done
for d in "$HB_R/data/misc_ce/0/rollback" "$HB_R/data/misc_de/0/rollback"; do
    chown 0:0 "$d" 2>/dev/null || true
    chmod 0700 "$d" 2>/dev/null || true
    chcon u:object_r:rollback_data_file:s0 "$d" 2>/dev/null || true
done
chown 1000:1000 "$HB_R/data/server_configurable_flags" 2>/dev/null || true
chmod 0775 "$HB_R/data/server_configurable_flags" 2>/dev/null || true
chcon u:object_r:server_configurable_flags_data_file:s0 "$HB_R/data/server_configurable_flags" 2>/dev/null || true
chown 0:0 "$HB_R/data/misc/user_uid" 2>/dev/null || true
chmod 0711 "$HB_R/data/misc/user_uid" 2>/dev/null || true
chown 0:0 "$HB_R/data/property" 2>/dev/null || true
chmod 0700 "$HB_R/data/property" 2>/dev/null || true
chcon u:object_r:property_data_file:s0 "$HB_R/data/property" 2>/dev/null || true
chown 0:0 "$HB_R/data/apex" 2>/dev/null || true
chmod 0755 "$HB_R/data/apex" 2>/dev/null || true
chcon u:object_r:apex_data_file:s0 "$HB_R/data/apex" 2>/dev/null || true
chown 1000:2000 "$HB_R/data/cache" 2>/dev/null || true
chmod 0770 "$HB_R/data/cache" 2>/dev/null || true
chcon u:object_r:cache_file:s0 "$HB_R/data/cache" 2>/dev/null || true
chown 1019:1019 "$HB_R/data/drm" 2>/dev/null || true
chmod 0770 "$HB_R/data/drm" 2>/dev/null || true
chcon u:object_r:drm_data_file:s0 "$HB_R/data/drm" 2>/dev/null || true

# KernelSU/YukiSU's package observer can end up watching the guest's
# /data/system inode. When the guest PackageManager rewrites packages.list,
# the tracker then runs in the guest mount namespace, reads the guest package
# list, and prunes the host's root allowlist. Rotate the guest system directory
# to a fresh inode each session (moving entries keeps their inodes/labels) so
# guest package writes do not hit a watched directory inode.
rotate_guest_system_dir() {
    _gs="$HB_GD/system"
    [ -d "$_gs" ] || return 0
    _gn="$HB_GD/.system.new.$$"
    rm -rf "$_gn"
    mkdir -p "$_gn" || return 1
    chown 1000:1000 "$_gn" 2>/dev/null || true
    chmod 0775 "$_gn" 2>/dev/null || true
    chcon u:object_r:system_data_file:s0 "$_gn" 2>/dev/null || true
    for _f in "$_gs"/* "$_gs"/.[!.]* "$_gs"/..?*; do
        [ -e "$_f" ] || [ -L "$_f" ] || continue
        mv "$_f" "$_gn"/ || return 1
    done
    rmdir "$_gs" || return 1
    mv "$_gn" "$_gs" || return 1
    return 0
}
if [ -d "$HB_GD/system" ]; then
    if rotate_guest_system_dir; then
        echo "guest /data/system: rotated directory inode"
    else
        echo "warning: could not rotate guest /data/system directory"
    fi
fi

# Guest init normally prepares these data directories; match Android ownership,
# modes and SELinux labels so apps can read idmaps and ART apex data.
mkdir -p "$HB_R/data/resource-cache" "$HB_R/data/misc/apexdata/com.android.art/dalvik-cache/arm64"
chown -R 1000:1000 "$HB_R/data/resource-cache" 2>/dev/null || true
chmod 0771 "$HB_R/data/resource-cache" 2>/dev/null || true
chcon -R u:object_r:resourcecache_data_file:s0 "$HB_R/data/resource-cache" 2>/dev/null || true
chown 0:0 "$HB_R/data/misc/apexdata" 2>/dev/null || true
chmod 0711 "$HB_R/data/misc/apexdata" 2>/dev/null || true
chcon u:object_r:apex_module_data_file:s0 "$HB_R/data/misc/apexdata" 2>/dev/null || true
chown -R 0:1000 "$HB_R/data/misc/apexdata/com.android.art" 2>/dev/null || true
chmod 0771 "$HB_R/data/misc/apexdata/com.android.art" 2>/dev/null || true
chmod 0755 "$HB_R/data/misc/apexdata/com.android.art/dalvik-cache" \
    "$HB_R/data/misc/apexdata/com.android.art/dalvik-cache/arm64" 2>/dev/null || true
chcon -R u:object_r:apex_art_data_file:s0 "$HB_R/data/misc/apexdata/com.android.art" 2>/dev/null || true

# Refresh guest APEX metadata and the zygote helper on every boot.
rm -rf "$HB_R/data/apex/decompressed" "$HB_R/data/apex/active"
mkdir -p "$HB_R/data/apex/decompressed" "$HB_R/data/apex/active"
cp "$HB_RUN"/capex/*.apex "$HB_R/data/apex/decompressed/" 2>/dev/null
chmod 644 "$HB_R/data/apex/decompressed/"*.apex 2>/dev/null
{
    echo '<?xml version="1.0" encoding="utf-8"?>'
    echo '<apex-info-list>'
    while IFS='|' read -r n path ver pre; do
        [ -n "$pre" ] || pre=$path
        part=SYSTEM
        case "$pre" in
            /system/system_ext/*|/system_ext/*) part=SYSTEM_EXT ;;
            /system/product/*|/product/*) part=PRODUCT ;;
        esac
        echo "  <apex-info moduleName=\"$n\" modulePath=\"$path\" preinstalledModulePath=\"$pre\" versionCode=\"$ver\" versionName=\"\" isFactory=\"true\" isActive=\"true\" lastUpdateMillis=\"0\" provideSharedApexLibs=\"false\" partition=\"$part\" />"
    done < "$HB_RUN/apex.list"
    echo '</apex-info-list>'
} > "$HB_R/data/apex/apex-info-list.xml"
chmod 644 "$HB_R/data/apex/apex-info-list.xml"
cp "$HB_W/zygote_exec" "$HB_R/data/zygote_exec" && chmod 755 "$HB_R/data/zygote_exec" || die "missing zygote_exec"

# Private /metadata for aconfig storage. HyperOS's /metadata is never used.
mount -t tmpfs tmpfs "$HB_R/metadata" || die "cannot mount private /metadata"
mount --bind /proc "$HB_R/proc"
mount --bind /dev/null "$HB_R/proc/sysrq-trigger" 2>/dev/null || die "could not hide /proc/sysrq-trigger"
mount --rbind /sys "$HB_R/sys"
# Use a recursive bind so /sys submounts come along (system_server aborts in
# ClatCoordinator if /sys/fs/bpf is an empty sysfs directory). Then overmount
# /sys/fs/bpf with a private bpf filesystem for the guest: LineageOS 24 expects
# a different netd BPF map schema than HyperOS 17, and its guest netbpfload
# must pin those maps/programs without touching HyperOS's /sys/fs/bpf.
mkdir -p "$HB_R/sys/fs/bpf"
mount -t bpf bpf "$HB_R/sys/fs/bpf" || die "guest private bpf mount failed"
chmod 1777 "$HB_R/sys/fs/bpf" 2>/dev/null || true
echo "guest bpf: private bpf filesystem mounted"
# Guest init does not run, so zygote creates its per-uid process groups under
# /sys/fs/cgroup itself. Give the guest a private cgroup2 subtree so its uid
# cgroups cannot collide with HyperOS's /sys/fs/cgroup/system and /apps
# directories; this overmounts the cgroup2 submount cloned by --rbind.
HB_CGROUP="/sys/fs/cgroup/hyperboot_$$"
if mkdir -p "$HB_CGROUP/system" "$HB_CGROUP/apps" 2>/dev/null; then
    chown 1000:1000 "$HB_CGROUP" "$HB_CGROUP/system" "$HB_CGROUP/apps" 2>/dev/null || true
    chmod 0775 "$HB_CGROUP" "$HB_CGROUP/system" "$HB_CGROUP/apps" 2>/dev/null || true
    if mount --bind "$HB_CGROUP" "$HB_R/sys/fs/cgroup"; then
        echo "guest cgroup: private subtree $HB_CGROUP"
    else
        echo "warning: guest cgroup bind mount failed"
    fi
else
    HB_CGROUP=
    echo "warning: could not create private guest cgroup subtree"
fi
mount --rbind /linkerconfig "$HB_R/linkerconfig"
for d in vendor odm vendor_dlkm; do [ -d "/$d" ] && mount --bind "/$d" "$HB_R/$d"; done
# HyperOS's vendor/odm overlays target HyperOS resource names and priorities
# (e.g. android.overlay.target at priority 500) that must not override the
# LineageOS framework and apps. The ROM's own vendor overlays are staged in
# /product/overlay by step 1, so mask the stock overlay directories here.
mkdir -p "$HB_RUN/overlay_mask"
for d in vendor odm; do
    if [ -d "$HB_R/$d/overlay" ]; then
        mount --bind "$HB_RUN/overlay_mask" "$HB_R/$d/overlay" || die "$d overlay mask failed"
    fi
done
# propd fills property gaps from the host, so a HyperOS /system/build.prop
# property that the guest does not define leaks into the guest. HyperOS sets
# media.settings.xml to /vendor/etc/media_profiles_vendor.xml, which stock
# vendor does not ship; the guest zygote aborts in MediaProfiles::getInstance
# trying to open it. Point it at the stock vendor profile instead. This is a
# view over the read-only guest system image, private to this mount namespace.
if [ -f "$HB_R/system/build.prop" ] && [ -f "$HB_R/vendor/etc/media_profiles_V1_0.xml" ]; then
    cp "$HB_R/system/build.prop" "$HB_RUN/system_build.prop" || die "cannot copy guest build.prop"
    "$BB" sed -i '/^media\.settings\.xml=/d' "$HB_RUN/system_build.prop"
    echo 'media.settings.xml=/vendor/etc/media_profiles_V1_0.xml' >> "$HB_RUN/system_build.prop"
    chcon u:object_r:system_file:s0 "$HB_RUN/system_build.prop" 2>/dev/null || true
    mount --bind "$HB_RUN/system_build.prop" "$HB_R/system/build.prop" || die "guest build.prop override mount failed"
    echo "guest property override: media.settings.xml=/vendor/etc/media_profiles_V1_0.xml"
fi

[ -x "$HB_R/system/bin/surfaceflinger" ] && [ -x "$HB_R/system/bin/bootanimation" ] || die "guest display binaries missing"
"$BB" chroot "$HB_R" /system/bin/linker64 --list /system/bin/surfaceflinger > /dev/null || die "guest surfaceflinger does not link"

# 3. Stop HyperOS's framework and hand the display to the guest. In backend
#    mode HyperOS keeps the display; the guest runs in its private namespace
#    with its SurfaceFlinger and boot animation skipped.
since=$(date "+%m-%d %H:%M:%S.000")
host_ss=$(pidof system_server 2>/dev/null)
if [ "$MODE" = go ]; then
hb_reset_crashrecovery
hb_pause_wpa_supplicant
[ "${HB_FREEZE_TELEPHONY:-1}" = 1 ] && hb_freeze_telephony
start_hangkick
start_return_chord
record_pids
hb_wake_lock
STOPPED=1
for s in zygote surfaceflinger; do setprop ctl.stop "$s"; done
"$BB" sh -c 'while true; do for s in zygote surfaceflinger; do [ "$(getprop init.svc.$s)" = running ] && setprop ctl.stop "$s"; done; sleep 1; done' &
HOLD=$!
sleep 4
if [ -n "$COMPOSER_SVC" ]; then
    setprop ctl.stop "$COMPOSER_SVC"
    i=0
    while [ $i -lt 30 ] && [ "$(getprop init.svc.$COMPOSER_SVC)" != stopped ]; do i=$((i+1)); sleep 0.1; done
    echo "composer stopped after $((i * 100)) ms"
    setprop ctl.start "$COMPOSER_SVC"
    sleep 0.5
    i=0
    while [ $i -lt 20 ] && ! timeout 2 service check android.hardware.graphics.composer3.IComposer/default 2>/dev/null | grep -q ': found'; do
        i=$((i+1)); sleep 0.1
    done
    echo "composer restarted after $((5 + i))00 ms"
fi
setprop ctl.stop surfaceflinger
i=0
while [ $i -lt 20 ] && pidof surfaceflinger >/dev/null; do
    kill -9 $(pidof surfaceflinger) 2>/dev/null
    i=$((i+1)); sleep 0.1
done
echo "$(date +%T) HyperOS UI stopped"
fi

# Stream every process's log to a file (all buffers, capped at about 48 MB), so
# app crashes and hangs are kept even after logd's own buffer rotates.
rm -f "$HB_W"/full_logcat.txt*
logcat -b all -T "$since" -f "$HB_W/full_logcat.txt" -r 16384 -n 2 >/dev/null 2>&1 &
LC=$!

# 4. Private binder registry, HAL-only bridge and guest property service.
rm -f "$HB_RUN/bridge_ready"
mount -t binder binder "$HB_P" || die "binderfs failed"
chmod 666 "$HB_P/binder" "$HB_P/hwbinder" "$HB_P/vndbinder"
touch "$HB_W/host_binder" && mount --bind /dev/binderfs/binder "$HB_W/host_binder" || die "cannot keep host binder"
for d in binder hwbinder vndbinder; do mount --bind "$HB_P/$d" "/dev/binderfs/$d" || die "bind $d failed"; done
mount --rbind /dev "$HB_R/dev"
mount -t tmpfs tmpfs "$HB_R/dev/socket"
touch "$HB_R/dev/socket/logdw" && mount --bind /dev/socket/logdw "$HB_R/dev/socket/logdw"
if [ "$(stat -c %d:%i "$HB_R/dev/binderfs/binder" 2>/dev/null)" != "$(stat -c %d:%i "$HB_P/binder" 2>/dev/null)" ]; then
    die "guest /dev/binderfs/binder does not match private binderfs"
fi
runcon u:r:servicemanager:s0 /system/bin/servicemanager > "$HB_W/sm.log" 2>&1 &
SM=$!
sleep 1
if ! kill -0 "$SM" 2>/dev/null; then
    echo "servicemanager: runcon failed: $(tail -n 2 "$HB_W/sm.log")"
    /system/bin/servicemanager > "$HB_W/sm.log" 2>&1 &
    SM=$!
    sleep 1
fi
echo "servicemanager context: $(tr -d '\0' < "/proc/$SM/attr/current" 2>/dev/null)"
"$HB_W/hb_bridge" "$HB_W/host_binder" "$HB_P/binder" "$HB_RUN/bridge_ready" -hal -apex="$HB_RUN/apex.list" > "$HB_W/bridge.log" 2>&1 &
BR=$!
i=0
while [ ! -f "$HB_RUN/bridge_ready" ] && kill -0 "$BR" 2>/dev/null && [ $i -lt 90 ]; do sleep 0.5; i=$((i+1)); done
[ -f "$HB_RUN/bridge_ready" ] || die "bridge not ready"
grep -q "guest stub dnsresolver: registered" "$HB_W/bridge.log" || die "bridge did not register the dnsresolver stub"
grep -q "guest stub media.audio_policy: registered (audio stub)" "$HB_W/bridge.log" || die "bridge did not register media.audio_policy stub"
grep -q "guest stub media.audio_flinger: registered (audio stub)" "$HB_W/bridge.log" || die "bridge did not register media.audio_flinger stub"
record_pids

"$HB_W/propd" "$HB_R" > "$HB_W/propd.log" 2>&1 &
PD=$!
i=0
while [ ! -S "$HB_R/dev/socket/property_service" ] && kill -0 "$PD" 2>/dev/null && [ $i -lt 40 ]; do sleep 0.5; i=$((i+1)); done
[ -S "$HB_R/dev/socket/property_service" ] || { cat "$HB_W/propd.log"; die "property service not ready"; }
grep "properties (" "$HB_W/propd.log"
grep "lmkd" "$HB_W/propd.log" || echo "warning: old propd (no lmkd stand-in); app startup will time out"

export ANDROID_ROOT=/system ANDROID_DATA=/data ANDROID_STORAGE=/storage
export ANDROID_ART_ROOT=/apex/com.android.art ANDROID_I18N_ROOT=/apex/com.android.i18n
export ANDROID_TZDATA_ROOT=/apex/com.android.tzdata
export ANDROID_BOOTLOGO=1 ANDROID_ASSETS=/system/app EXTERNAL_STORAGE=/sdcard ASEC_MOUNTPOINT=/mnt/asec
unset BOOTCLASSPATH DEX2OATBOOTCLASSPATH SYSTEMSERVERCLASSPATH STANDALONE_SYSTEMSERVER_JARS
unset ANDROID_SOCKET_zygote ANDROID_SOCKET_usap_pool_primary
# Guest init normally runs netbpfload before netd and zygote. HyperOS has
# already loaded its own BPF maps/programs, so the guest loader's root-only
# "no BPF objects exist yet" check would fail; hb_bpfuid retains capabilities
# while running it as uid 1000 so it takes the mainline-module path and pins
# the guest schema only in the private bpffs mounted above.
"$HB_W/hb_bpfuid" --chroot "$HB_R" --context u:r:bpfloader:s0 \
    /apex/com.android.tethering/bin/netbpfload > "$HB_W/netbpfload.log" 2>&1
BPF_RC=$?
timeout 10 logcat -d -s NetBpfLoad -T "$since" > "$HB_W/netbpfload_logcat.txt" 2>/dev/null
echo "guest netbpfload: exit $BPF_RC"
if [ "$BPF_RC" != 0 ]; then
    tail -n 20 "$HB_W/netbpfload.log"
    tail -n 20 "$HB_W/netbpfload_logcat.txt"
    die "guest BPF load failed"
fi
for m in map_netd_configuration_map map_netd_uid_owner_map map_netd_uid_permission_map \
    map_netd_cookie_tag_map map_netd_data_saver_enabled_map map_netd_ingress_discard_map \
    map_netd_local_net_access_map map_netd_local_net_blocked_uid_map \
    map_netd_local_net_uid_host_allowlist_map map_netd_local_net_cache_generation_id_map \
    map_netd_uid_migration_enabled_map map_netd_permission_propagation_enabled_map \
    map_netd_local_net_note_op_enabled_map map_netd_uid_permission_chunk_map \
    map_netd_l4s_accecn_enabled_map map_netd_loopback_access_metrics_enabled_map \
    map_netd_loopback_checks_enabled_map; do
    [ -e "$HB_R/sys/fs/bpf/netd_shared/$m" ] || die "guest BPF map missing: $m"
done
echo "guest bpf maps: $(ls "$HB_R/sys/fs/bpf/netd_shared" 2>/dev/null | wc -l) in netd_shared, $(ls "$HB_R/sys/fs/bpf/net_shared" 2>/dev/null | wc -l) in net_shared"
# netbpfload (non-root mode) only loads mainline tethering/netd BPF maps and
# does not exec the platform bpfloader. Load the platform BPF objects too
# (gpuMem/gpuWork/cputimeinstate/memevents/...), which system_server reads via
# libmeminfo and other services. It runs as root in the bpfloader domain.
timeout 30 "$HB_W/hb_bpfuid" --chroot "$HB_R" \
    --current-context u:r:bpfloader:s0 --kmsg-fd --uid 0 --gid 0 --caps all \
    /system/bin/bpfloader > "$HB_W/platform_bpfloader.log" 2>&1
BPF_RC=$?
echo "guest platform bpfloader: exit $BPF_RC"
if [ "$BPF_RC" != 0 ]; then
    tail -n 20 "$HB_W/platform_bpfloader.log"
    die "guest platform BPF load failed"
fi
[ -e "$HB_R/sys/fs/bpf/map_gpuMem_gpu_mem_total_map" ] || die "guest GPU BPF map missing"
# netbpfload ran as uid 1000, so it created its bpf directories owned by
# 1000:1000. ClatCoordinator requires the net_shared directory itself to be
# root:root (like init-created bpffs directories), so restore that ownership.
for d in "$HB_R/sys/fs/bpf" "$HB_R/sys/fs/bpf/"*; do
    [ -d "$d" ] || continue
    chown 0:0 "$d" 2>/dev/null || true
    chmod 1777 "$d" 2>/dev/null || true
done
{
    ls -ldZ "$HB_R/sys/fs/bpf" "$HB_R/sys/fs/bpf/"* 2>/dev/null
    ls -lZ "$HB_R/sys/fs/bpf/net_shared" 2>/dev/null | head -30
} > "$HB_W/bpf_listing.txt"
if [ "$MODE" = bpfprobe ]; then
    echo "RESULT: bpf probe ok"
    exit 0
fi
DERIVE_ARGS=""
DV_CODE=$(sed -n 's/^ro.build.version.codename=//p' "$HB_R/system/build.prop" 2>/dev/null | tail -n 1)
DV_SDK=$(sed -n 's/^ro.build.version.sdk=//p' "$HB_R/system/build.prop" 2>/dev/null | tail -n 1)
DV_KNOWN=$(sed -n 's/^ro.build.version.known_codenames=//p' "$HB_R/system/build.prop" 2>/dev/null | tail -n 1)
if [ -n "$DV_CODE" ] && [ "$DV_CODE" != REL ] && [ -n "$DV_SDK" ] && [ -n "$DV_KNOWN" ]; then
    DERIVE_ARGS="--override-device-sdk-version=$DV_SDK --override-device-codename=$DV_CODE --override-device-known-codenames=$DV_KNOWN"
    echo "derive_classpath: preview image overrides (SDK $DV_SDK, codename $DV_CODE)"
fi
# shellcheck disable=SC2086
"$BB" chroot "$HB_R" /apex/com.android.sdkext/bin/derive_classpath $DERIVE_ARGS /data/classpath || die "derive_classpath failed"
while read -r cmd name value; do
    [ "$cmd" = export ] && export "$name=$value"
done < "$HB_R/data/classpath"
[ -n "$BOOTCLASSPATH" ] || die "empty BOOTCLASSPATH"

# 5. Guest security daemons. Run them in the SELinux domains and UIDs/GIDs
# that init would use: keystore2's own domain is part of its access checks
# (system_server is allowed to call u:r:keystore:s0, not u:r:ksu:s0).
chown -R 1017:1017 "$HB_R/data/misc/keystore" 2>/dev/null || true
chmod 0700 "$HB_R/data/misc/keystore" 2>/dev/null || true
chmod 0600 "$HB_R/data/misc/keystore"/* 2>/dev/null || true
chcon -R u:object_r:keystore_data_file:s0 "$HB_R/data/misc/keystore" 2>/dev/null || true
"$HB_W/hb_bpfuid" --chroot "$HB_R" --context u:r:keystore:s0 \
    --uid 1017 --gid 1017 --groups 1007,3009 --caps none \
    /system/bin/keystore2 /data/misc/keystore > "$HB_W/keystore2.log" 2>&1 &
KS=$!
sleep 2
chown -R 1000:0 "$HB_R/data/misc/gatekeeper" 2>/dev/null || true
chmod 0700 "$HB_R/data/misc/gatekeeper" 2>/dev/null || true
chmod 0600 "$HB_R/data/misc/gatekeeper"/* 2>/dev/null || true
chcon -R u:object_r:gatekeeper_data_file:s0 "$HB_R/data/misc/gatekeeper" 2>/dev/null || true
"$HB_W/hb_bpfuid" --chroot "$HB_R" --context u:r:gatekeeperd:s0 \
    --uid 1000 --gid 0 --caps none \
    /system/bin/gatekeeperd /data/misc/gatekeeper > "$HB_W/gatekeeperd.log" 2>&1 &
GK=$!
if [ -x "$HB_R/system/bin/credstore" ]; then
    chown -R 1076:1076 "$HB_R/data/misc/credstore" 2>/dev/null || true
    chmod 0700 "$HB_R/data/misc/credstore" 2>/dev/null || true
    chmod 0600 "$HB_R/data/misc/credstore"/* 2>/dev/null || true
    chcon -R u:object_r:credstore_data_file:s0 "$HB_R/data/misc/credstore" 2>/dev/null || true
    "$HB_W/hb_bpfuid" --chroot "$HB_R" --context u:r:credstore:s0 \
        --uid 1076 --gid 1076 --caps none \
        /system/bin/credstore /data/misc/credstore > "$HB_W/credstore.log" 2>&1 &
    CS=$!
fi
sleep 1
record_pids

# 6. Guest SurfaceFlinger + boot animation (never started in backend mode).
if [ "$MODE" = go ]; then
"$BB" chroot "$HB_R" /system/bin/surfaceflinger > /dev/null 2>&1 &
SF=$!
i=0
while [ $i -lt 30 ] && kill -0 "$SF" 2>/dev/null; do
    timeout 2 service check SurfaceFlingerAIDL 2>/dev/null | grep -q ': found' && break
    sleep 0.5; i=$((i+1))
done
if kill -0 "$SF" 2>/dev/null; then
    echo "guest surfaceflinger: running (pid $SF, wait $((i * 500)) ms)"
else
    echo "guest surfaceflinger: EXITED"
fi
"$BB" chroot "$HB_R" /system/bin/bootanimation > "$HB_W/anim.log" 2>&1 &
AN=$!
record_pids
else
    echo "guest surfaceflinger: skipped (backend test, HyperOS keeps display)"
fi

# 7. Guest zygote + system_server in a pivoted namespace.
PUT=
for d in mnt postinstall; do
    [ -d "$HB_R/$d" ] && { PUT=$d; break; }
done
[ -n "$PUT" ] || die "no guest directory available for pivot_root"
{
    echo '#!/system/bin/sh'
    echo "/system/bin/umount -l /$PUT 2>/dev/null || /system/bin/toybox umount -l /$PUT 2>/dev/null"
    echo "if awk '\$5 ~ \"^/$PUT(/|\$)\"' /proc/self/mountinfo | grep -q .; then"
    echo "    echo 'FATAL: HyperOS mounts still under /$PUT'; exit 1"
    echo "fi"
    echo "/system/bin/mount -t tmpfs tmpfs /mnt 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /mnt 2>/dev/null"
    echo '/system/bin/mount --make-shared /mnt 2>/dev/null || /system/bin/toybox mount --make-shared /mnt 2>/dev/null || true'
    echo '/system/bin/mkdir -p /mnt/user/0 /mnt/installer /mnt/androidwritable'
    # The WebView zygote aborts if /mnt/expand is missing; installd expects
    # ASEC_MOUNTPOINT to exist.
    echo '/system/bin/mkdir -p /mnt/expand && /system/bin/chmod 0771 /mnt/expand && /system/bin/chown 1000:1000 /mnt/expand'
    echo '/system/bin/mkdir -p /mnt/asec && /system/bin/chmod 0771 /mnt/asec && /system/bin/chown 0:1000 /mnt/asec'
    echo 'for v in installer androidwritable; do'
    echo '    /system/bin/mount --rbind /mnt/user /mnt/$v 2>/dev/null || /system/bin/toybox mount --rbind /mnt/user /mnt/$v 2>/dev/null || true'
    echo '    /system/bin/mount --make-rslave /mnt/$v 2>/dev/null || /system/bin/toybox mount --make-rslave /mnt/$v 2>/dev/null || true'
    echo 'done'
    echo '/system/bin/mount --bind /data/user/0 /data/data 2>/dev/null || /system/bin/toybox mount --bind /data/user/0 /data/data 2>/dev/null || true'
    echo '/system/bin/mount -t tmpfs tmpfs /data_mirror 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /data_mirror 2>/dev/null || true'
    echo '/system/bin/mkdir -p /data_mirror/data_de/null/0 /data_mirror/data_ce/null/0 /data_mirror/cur_profiles /data_mirror/ref_profiles'
    echo '/system/bin/chmod -R 777 /data_mirror 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/user_de/0 /data_mirror/data_de/null/0 2>/dev/null || /system/bin/toybox mount --bind /data/user_de/0 /data_mirror/data_de/null/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/user/0 /data_mirror/data_ce/null/0 2>/dev/null || /system/bin/toybox mount --bind /data/user/0 /data_mirror/data_ce/null/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/misc/profiles/cur /data_mirror/cur_profiles 2>/dev/null || /system/bin/toybox mount --bind /data/misc/profiles/cur /data_mirror/cur_profiles 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/misc/profiles/ref /data_mirror/ref_profiles 2>/dev/null || /system/bin/toybox mount --bind /data/misc/profiles/ref /data_mirror/ref_profiles 2>/dev/null || true'
    echo '/system/bin/mount -t tmpfs tmpfs /storage 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /storage 2>/dev/null || true'
    echo '/system/bin/mkdir -p /storage/emulated/0 /mnt/user/0/emulated'
    echo '/system/bin/mount --bind /data/media/0 /storage/emulated/0 2>/dev/null || /system/bin/toybox mount --bind /data/media/0 /storage/emulated/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/media/0 /mnt/user/0/emulated 2>/dev/null || /system/bin/toybox mount --bind /data/media/0 /mnt/user/0/emulated 2>/dev/null || true'
    echo '/system/bin/mkdir -p /metadata/aconfig/flags /metadata/aconfig/maps /metadata/aconfig/boot'
    echo '/system/bin/chmod -R 775 /metadata/aconfig'
    echo '/system/bin/timeout 30 /system/bin/aconfigd-system platform-init > /data/aconfigd.log 2>&1; echo "exit $?" >> /data/aconfigd.log'
    echo '/system/bin/chown -R 1000:1000 /metadata/aconfig/flags /metadata/aconfig/maps /metadata/aconfig/boot'
    echo '(/system/bin/installd > /data/installd.log 2>&1; echo "exit $?" >> /data/installd.log) &'
    echo '/system/bin/idmap2d > /data/idmap2d.log 2>&1 &'
    echo '(/apex/com.android.art/bin/artd > /data/artd.log 2>&1; echo "exit $?" >> /data/artd.log) &'
    echo '(/system/bin/storaged > /data/storaged.log 2>&1; echo "exit $?" >> /data/storaged.log) &'
    echo '/data/zygote_exec &'
    echo 'echo $! > /data/zygote.pid'
    echo 'wait'
} > "$HB_R/data/zygote_launch.sh"
chmod 755 "$HB_R/data/zygote_launch.sh"
rm -f "$HB_R/data/zygote.pid" "$HB_W/zygote_logcat.txt" "$HB_W/system_logcat.txt"
# Guest init never runs, so sockets made by zygote_exec would otherwise keep
# the fresh tmpfs label (socket_device) and system_server could not connect.
(
    i=0; zy=0; usap=0
    while [ $i -lt 1200 ]; do
        if [ "$zy" = 0 ] && [ -S "$HB_R/dev/socket/zygote" ]; then
            chcon u:object_r:zygote_socket:s0 "$HB_R/dev/socket/zygote" 2>/dev/null && zy=1
        fi
        if [ "$usap" = 0 ] && [ -S "$HB_R/dev/socket/usap_pool_primary" ]; then
            chcon u:object_r:zygote_socket:s0 "$HB_R/dev/socket/usap_pool_primary" 2>/dev/null && usap=1
        fi
        if [ "$zy" = 1 ] && [ "$usap" = 1 ]; then
            echo "$(date +%T) guest zygote sockets labeled zygote_socket"
            break
        fi
        sleep 0.05; i=$((i+1))
    done
) &
ZW=$!
"$BB" unshare -m --propagation private "$BB" sh -c "cd '$HB_R' || exit 1; '$BB' mount --make-rprivate /; if ! '$BB' pivot_root . '$PUT'; then '$BB' mount --bind . . && '$BB' pivot_root . '$PUT' || exit 1; fi; exec /system/bin/sh /data/zygote_launch.sh" > "$HB_W/zygote.log" 2>&1 &
ZY=$!
record_pids

# 8. Wait for the guest system_server, then keep the session alive until the
#    user asks to return or the guest framework dies. Backend mode watches
#    for a while without touching HyperOS and then tears the guest down.
i=0
wait_max=180
[ "$MODE" = backend ] && wait_max=90
while [ $i -lt "$wait_max" ] && kill -0 "$ZY" 2>/dev/null; do
    sleep 1; i=$((i+1))
    for p in $(pidof system_server 2>/dev/null); do
        case " $host_ss " in *" $p "*) ;; *) SS=$p ;; esac
    done
    [ -n "$SS" ] && break
    if [ -f "$HB_REQUEST" ] || [ -f "$HB_GD/return_request" ]; then
        echo "return requested during boot"
        break
    fi
    restart_chord_if_needed
done
ZP=$(cat "$HB_R/data/zygote.pid" 2>/dev/null)
echo "guest zygote: ${ZP:-no pid} (launcher pid $ZY)"
if [ -z "$SS" ]; then
    timeout 10 logcat -d --pid="${ZP:-$ZY}" -T "$since" > "$HB_W/zygote_logcat.txt" 2>/dev/null
    SS=$(grep -o 'Forked child process [0-9][0-9]*' "$HB_W/zygote_logcat.txt" 2>/dev/null | tail -n 1 | awk '{print $NF}')
fi
BACKEND_OK=0
if [ -n "$SS" ]; then
    echo "guest system_server: forked (pid $SS)"
    if [ -r "/proc/$SS/status" ]; then
        grep -E '^(Uid|Gid|CapInh|CapPrm|CapEff|CapBnd|CapAmb|NoNewPrivs):' "/proc/$SS/status" > "$HB_W/guest_ss_status.txt" 2>/dev/null || true
        tr -d '\000' < "/proc/$SS/attr/current" > "$HB_W/guest_ss_context.txt" 2>/dev/null || true
        echo "guest system_server context: $(cat "$HB_W/guest_ss_context.txt" 2>/dev/null)"
        echo "guest system_server caps: $(grep -E '^(CapEff|CapPrm|CapBnd):' "$HB_W/guest_ss_status.txt" 2>/dev/null | tr '\n' ' ')"
    fi
    record_pids
    if [ "$MODE" = backend ]; then
        sleep 30
        if kill -0 "$SS" 2>/dev/null; then
            BACKEND_OK=1
            echo "guest system_server: running after 30s (backend test)"
        else
            echo "guest system_server: exited (backend test)"
        fi
        timeout 10 logcat -d --pid="$SS" -T "$since" > "$HB_W/system_logcat.txt" 2>/dev/null
    else
        elapsed=0
        while kill -0 "$SS" 2>/dev/null; do
            sleep 2; elapsed=$((elapsed+2))
            if [ "$elapsed" -ge 30 ] && [ ! -f "$HB_OK" ]; then
                if kill -0 "$SF" 2>/dev/null; then
                    touch "$HB_OK"
                    echo "guest session ready (system_server + SurfaceFlinger running)"
                else
                    echo "guest surfaceflinger is not running; restoring HyperOS"
                    break
                fi
            fi
            if [ "$elapsed" -ge 20 ] && ! kill -0 "$SF" 2>/dev/null; then
                echo "guest surfaceflinger exited; restoring HyperOS"
                break
            fi
            if [ -f "$HB_REQUEST" ] || [ -f "$HB_GD/return_request" ]; then
                echo "return requested"
                break
            fi
            restart_chord_if_needed
        done
        if kill -0 "$SS" 2>/dev/null; then :; else echo "guest system_server exited; restoring HyperOS"; fi
        timeout 10 logcat -d --pid="$SS" -T "$since" > "$HB_W/system_logcat.txt" 2>/dev/null
    fi
else
    echo "guest system_server: not forked"
    timeout 10 logcat -d --pid="${ZP:-$ZY}" -T "$since" > "$HB_W/zygote_logcat.txt" 2>/dev/null
fi

SSPID=$SS
echo "=== bridge ==="
grep -E "HAL-only|apex|guest stub|sync:|REFUSED|fail|died" "$HB_W/bridge.log" 2>/dev/null | tail -n 15
echo "=== properties ==="
tail -n 10 "$HB_W/propd.log" 2>/dev/null
echo "=== guest daemon logs ==="
for f in aconfigd installd idmap2d artd storaged; do
    echo "-- $f"
    tail -n 4 "$HB_R/data/$f.log" 2>/dev/null
done
echo "=== netbpfload ==="
tail -n 6 "$HB_W/netbpfload_logcat.txt" 2>/dev/null
echo "=== boot stages reached ==="
grep -E "SystemServerTiming: Start|Starting phase" "$HB_W/system_logcat.txt" 2>/dev/null | tail -n 12
[ -n "$SSPID" ] && { echo "=== denials for guest system_server ==="; dmesg | grep -E "avc:.*pid=$SSPID " | tail -n 10; }
if [ "$MODE" = backend ]; then
    echo "=== zygote stderr ==="
    tail -n 10 "$HB_R/data/zygote_stderr.log" 2>/dev/null
    if [ "$BACKEND_OK" = 1 ]; then
        echo "RESULT: backend test ok"
        exit 0
    fi
    echo "RESULT: backend test failed"
    exit 1
fi
# restore() runs from the EXIT trap and hands the screen back to HyperOS.
exit 0
