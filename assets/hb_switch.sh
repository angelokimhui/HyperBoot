#!/system/bin/sh
# HyperBoot userspace switch for Xiaomi 15 (dada) on HyperOS.
#
# Runs LineageOS from a GSI image under /data/local/tmp/hyperboot while the
# HyperOS kernel, vendor and radio stay in place. HyperOS's zygote and
# SurfaceFlinger stop for the session; guest SurfaceFlinger, zygote and
# system_server take over the display inside a private mount namespace.
#
#   su -c sh /data/local/tmp/hyperboot/hb_switch.sh dry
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
    [ -f "$HB_W/system.img" ] || { echo "Missing $HB_W/system.img (install LineageOS 24.0 first)"; return 1; }
    for f in hb_bridge zygote_exec propd; do
        [ -x "$HB_W/$f" ] || { echo "Missing executable $HB_W/$f"; return 1; }
    done
    for m in REFUSED android.hardware.biometrics. HAL-only IApexService android.os.IVold android.net.INetd '(netd stub)' '(dnsresolver stub)' '(audio stub)'; do
        grep -qa "$m" "$HB_W/hb_bridge" || { echo "Old hb_bridge: install the newest build"; return 1; }
    done
    return 0
}

case "$1" in
dry|go|return|status)
    hb_check_target || exit 1
    if [ "$1" = dry ] || [ "$1" = go ]; then
        require_files || exit 1
    fi
    case "$1" in
    dry)
        rm -f "$HB_LOG"
        "$BB" unshare -m --propagation private "$BB" sh "$HB_W/hb_switch.sh" --inside dry > "$HB_LOG" 2>&1
        rc=$?
        cat "$HB_LOG"
        exit $rc
        ;;
    go)
        if [ -f "$HB_SESSION" ]; then
            echo "A HyperBoot session is already active. Return to HyperOS first."
            exit 1
        fi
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
        if [ -f "$HB_W/system.img" ]; then ls -lh "$HB_W/system.img"; else echo "system.img: missing"; fi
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
        while [ $i -lt 80 ] && [ -f "$HB_SESSION" ]; do sleep 0.5; i=$((i+1)); done
        if [ -f "$HB_SESSION" ]; then
            echo "Return request timed out; asking the session to restore..."
            ip=$(cat "$HB_PID" 2>/dev/null)
            [ -n "$ip" ] && kill -TERM "$ip" 2>/dev/null
            i=0
            while [ $i -lt 30 ] && [ -f "$HB_SESSION" ]; do sleep 0.5; i=$((i+1)); done
        fi
        if [ -f "$HB_SESSION" ]; then
            echo "Forcing guest teardown and restarting HyperOS UI..."
            hb_kill_guest_pids
            rm -f "$HB_SESSION" "$HB_OK" "$HB_REQUEST"
            hb_start_host_ui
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
    # Backstop in case the inner script exited before restoring HyperOS.
    hb_start_host_ui
    hb_wake_unlock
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
    rm -f "$HB_SESSION" "$HB_OK" "$HB_REQUEST" "$HB_PID" "$HB_PIDS"
    if [ "$host_ok" = 1 ]; then
        echo "RESULT: HyperOS restored"
        sleep 8
        # Shared storage comes back some time after the UI; wait until it is writable.
        i=0
        while [ $i -lt 60 ] && ! cp -f "$HB_LOG" "$HB_OUT" 2>/dev/null; do sleep 2; i=$((i+1)); done
        cat "$HB_W/full_logcat.txt.2" "$HB_W/full_logcat.txt.1" "$HB_W/full_logcat.txt" 2>/dev/null |
            "$BB" gzip > /sdcard/Download/hyperboot_logcat.txt.gz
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
    echo "Usage: su -c sh $0 dry|go|return|status"
    exit 1
    ;;
esac

BR= SM= SF= AN= ZY= SS= KS= GK= CS= PD= HOLD= STOPPED= KW_PIDS= ZW= LC=
killtree() { hb_kill_tree "$1"; }
record_pids() {
    : > "$HB_PIDS"
    for p in $ZY $SS $SF $AN $KS $GK $CS $PD $SM $BR $LC; do
        case "$p" in ''|*[!0-9]*) continue ;; esac
        echo "$p" >> "$HB_PIDS"
    done
}
restore() {
    for p in $KW_PIDS; do killtree "$p"; done
    KW_PIDS=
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
        echo "$(date +%T) HyperOS display and framework restarted"
    fi
    rm -f "$HB_W/key_up" "$HB_W/key_down"
}
finish() {
    restore
    sleep 1
    umount -l "$HB_R/data" 2>/dev/null
    umount -l "$HB_R/apex" 2>/dev/null
    umount -l "$HB_R/metadata" 2>/dev/null
    umount -l "$HB_R" 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l "/dev/binderfs/$d" 2>/dev/null; done
    umount -l "$HB_P" 2>/dev/null
    umount -l "$HB_W/host_binder" 2>/dev/null
    rm -f "$HB_W/host_binder"
    rm -rf "$HB_RUN"
    rm -f "$HB_PID"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP
die() { echo "RESULT: $1"; exit 1; }
[ "$MODE" = dry ] || [ "$MODE" = go ] || die "unknown inside mode"
if [ "$MODE" = go ]; then echo $$ > "$HB_PID"; fi
echo "script: HyperBoot switch ($MODE)"

# 1. Mount the GSI read-only and expose its APEX modules.
rm -rf "$HB_RUN"
mkdir -p "$HB_R" "$HB_P" "$HB_RUN/payload" "$HB_RUN/capex"
chcon u:object_r:ksu_file:s0 "$HB_W/system.img" 2>/dev/null || true
mount -t ext4 -o ro,loop "$HB_W/system.img" "$HB_R" || die "rootfs mount failed"
mount -t tmpfs tmpfs "$HB_R/apex" || die "guest /apex mount failed"
rm -rf "$HB_RUN/capex"; mkdir -p "$HB_RUN/capex"
for f in "$HB_R"/system/apex/* "$HB_R"/system/system_ext/apex/*; do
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
    "$HB_R/data/misc/adb" \
    "$HB_R/data/media/obb" "$HB_R/data/app-private" "$HB_R/data/app-ephemeral" "$HB_R/data/app-asec" \
    "$HB_R/data/app-staging" "$HB_R/data/app-lib" \
    "$HB_R/data/misc_ce/0/storaged" "$HB_R/data/misc_de/0/storaged" "$HB_R/data/misc/storaged" \
    "$HB_R/data/anr" "$HB_R/data/app" "$HB_R/data/data" "$HB_R/data/local/tmp" \
    "$HB_R/data/media/0/Android" "$HB_R/data/media/0/Download" \
    "$HB_R/data/resource-cache" "$HB_R/data/rollback" "$HB_R/data/incremental" || die "cannot create guest /data skeleton"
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
        part=SYSTEM; case "$pre" in /system/system_ext/*) part=SYSTEM_EXT ;; esac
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
mount --bind /sys "$HB_R/sys"
mount --rbind /linkerconfig "$HB_R/linkerconfig"
for d in vendor odm vendor_dlkm; do [ -d "/$d" ] && mount --bind "/$d" "$HB_R/$d"; done

[ -x "$HB_R/system/bin/surfaceflinger" ] && [ -x "$HB_R/system/bin/bootanimation" ] || die "guest display binaries missing"
"$BB" chroot "$HB_R" /system/bin/linker64 --list /system/bin/surfaceflinger > /dev/null || die "guest surfaceflinger does not link"

# 3. Stop HyperOS's framework and hand the display to the guest.
since=$(date "+%m-%d %H:%M:%S.000")
host_ss=$(pidof system_server 2>/dev/null)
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

# Volume Up + Volume Down together requests a return to HyperOS.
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
start_key_watch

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
unset BOOTCLASSPATH DEX2OATBOOTCLASSPATH SYSTEMSERVERCLASSPATH STANDALONE_SYSTEMSERVER_JARS
unset ANDROID_SOCKET_zygote ANDROID_SOCKET_usap_pool_primary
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

# 5. Guest security daemons.
"$BB" chroot "$HB_R" /system/bin/keystore2 /data/misc/keystore > "$HB_W/keystore2.log" 2>&1 &
KS=$!
sleep 2
"$BB" chroot "$HB_R" /system/bin/gatekeeperd /data/misc/gatekeeper > "$HB_W/gatekeeperd.log" 2>&1 &
GK=$!
if [ -x "$HB_R/system/bin/credstore" ]; then
    "$BB" chroot "$HB_R" /system/bin/credstore /data/misc/credstore > "$HB_W/credstore.log" 2>&1 &
    CS=$!
fi
sleep 1
record_pids

# 6. Guest SurfaceFlinger + boot animation.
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
    # The WebView zygote aborts if /mnt/expand is missing.
    echo '/system/bin/mkdir -p /mnt/expand && /system/bin/chmod 0771 /mnt/expand && /system/bin/chown 1000:1000 /mnt/expand'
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
#    user asks to return or the guest framework dies.
i=0
while [ $i -lt 180 ] && kill -0 "$ZY" 2>/dev/null; do
    sleep 1; i=$((i+1))
    for p in $(pidof system_server 2>/dev/null); do
        case " $host_ss " in *" $p "*) ;; *) SS=$p ;; esac
    done
    [ -n "$SS" ] && break
    if [ -f "$HB_REQUEST" ] || [ -f "$HB_GD/return_request" ]; then
        echo "return requested during boot"
        break
    fi
done
ZP=$(cat "$HB_R/data/zygote.pid" 2>/dev/null)
echo "guest zygote: ${ZP:-no pid} (launcher pid $ZY)"
if [ -z "$SS" ]; then
    timeout 10 logcat -d --pid="${ZP:-$ZY}" -T "$since" > "$HB_W/zygote_logcat.txt" 2>/dev/null
    SS=$(grep -o 'Forked child process [0-9][0-9]*' "$HB_W/zygote_logcat.txt" 2>/dev/null | tail -n 1 | awk '{print $NF}')
fi
if [ -n "$SS" ]; then
    echo "guest system_server: forked (pid $SS)"
    record_pids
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
    done
    if kill -0 "$SS" 2>/dev/null; then :; else echo "guest system_server exited; restoring HyperOS"; fi
    timeout 10 logcat -d --pid="$SS" -T "$since" > "$HB_W/system_logcat.txt" 2>/dev/null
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
echo "=== boot stages reached ==="
grep -E "SystemServerTiming: Start|Starting phase" "$HB_W/system_logcat.txt" 2>/dev/null | tail -n 12
[ -n "$SSPID" ] && { echo "=== denials for guest system_server ==="; dmesg | grep -E "avc:.*pid=$SSPID " | tail -n 10; }
# restore() runs from the EXIT trap and hands the screen back to HyperOS.
exit 0
