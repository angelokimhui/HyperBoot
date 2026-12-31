# HyperBoot shared paths and helpers. Sourced by hb_switch.sh and hb_return.sh.
HB_W=/data/local/tmp/hyperboot
HB_R=$HB_W/rootfs
HB_SYSTEM_IMG=$HB_W/system.img
HB_SEXT_IMG=$HB_W/system_ext.img
HB_PRODUCT_IMG=$HB_W/product.img
HB_OVL=$HB_W/overlays
HB_GD=$HB_W/guestdata
HB_P=$HB_W/binderfs
HB_RUN=$HB_W/run
HB_LOG=$HB_W/hyperboot.log
HB_OUT=/sdcard/Download/hyperboot.txt
HB_SESSION=$HB_W/session_active
HB_OK=$HB_W/session_ok
HB_REQUEST=$HB_W/return_request
HB_PID=$HB_W/inside.pid
HB_PIDS=$HB_W/session.pids
HB_HANKKICK=$HB_W/hb_hang_kick
HB_CHORD=$HB_W/hb_return_chord
HB_HANKKICK_PID=$HB_W/hangkick.pid
HB_CHORD_PID=$HB_W/chord.pid
HB_WPA_PAUSED=$HB_W/wpa.paused
HB_TELEPHONY_FROZEN=$HB_W/telephony.frozen

hb_find_busybox() {
    for c in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /system/bin/busybox; do
        [ -x "$c" ] && { echo "$c"; return 0; }
    done
    c=$(command -v busybox 2>/dev/null)
    [ -n "$c" ] && [ -x "$c" ] && { echo "$c"; return 0; }
    return 1
}

hb_check_target() {
    HB_DEVICE=$(getprop ro.product.device 2>/dev/null)
    HB_HYPER=$(getprop ro.mi.os.version.name 2>/dev/null)
    [ -n "$HB_HYPER" ] || HB_HYPER=$(getprop ro.miui.ui.version.name 2>/dev/null)
    [ -n "$HB_HYPER" ] || HB_HYPER=$(getprop ro.mi.os.version.code 2>/dev/null)
    [ -n "$HB_HYPER" ] || HB_HYPER=$(getprop ro.mi.os.version.incremental 2>/dev/null)
    [ "$HB_DEVICE" = dada ] && [ -n "$HB_HYPER" ] || {
        echo "Refusing: HyperBoot targets Xiaomi 15 (dada) running HyperOS; found device '$HB_DEVICE', HyperOS '$HB_HYPER'."
        return 1
    }
    return 0
}

hb_kill_tree() {
    p=$1
    case "$p" in ''|*[!0-9]*) return 0 ;; esac
    [ "$p" = "$$" ] && return 0
    for c in $(cat "/proc/$p/task/$p/children" 2>/dev/null); do
        hb_kill_tree "$c"
    done
    kill -9 "$p" 2>/dev/null
    return 0
}

hb_kill_guest_pids() {
    [ -f "$HB_PIDS" ] || return 0
    while read -r p; do
        case "$p" in ''|*[!0-9]*) continue ;; esac
        hb_kill_tree "$p"
    done < "$HB_PIDS"
    return 0
}

hb_wake_lock() {
    echo hyperboot > /sys/power/wake_lock 2>/dev/null
}

hb_wake_unlock() {
    echo hyperboot > /sys/power/wake_unlock 2>/dev/null
}

hb_host_ui_started() {
    [ "$(getprop init.svc.zygote 2>/dev/null)" = running ] &&
    [ "$(getprop init.svc.surfaceflinger 2>/dev/null)" = running ] &&
    pidof system_server >/dev/null 2>&1
}

# Reset only volatile Xiaomi RescueParty/crashrecovery counters. Persistent
# persist.* state is never touched. Imported from HyperLinux's switching flow.
hb_reset_crashrecovery() {
    setprop crashrecovery.boot_mitigation_start -3600001 2>/dev/null || true
    setprop crashrecovery.rescue_boot_count 0 2>/dev/null || true
    setprop crashrecovery.rescue_boot_start 0 2>/dev/null || true
    setprop crashrecovery.attempting_reboot false 2>/dev/null || true
    setprop crashrecovery.attempting_factory_reset false 2>/dev/null || true
    echo "rescue: cleared volatile crashrecovery window (rescue_boot_count=$(getprop crashrecovery.rescue_boot_count 2>/dev/null))"
}

# Pause wpa_supplicant before stopping the framework so the live Wi-Fi
# association is not deauthenticated when host zygote/system_server go away.
hb_pause_wpa_supplicant() {
    rm -f "$HB_WPA_PAUSED" 2>/dev/null || true
    _paused=""
    for _wp in $(pidof wpa_supplicant 2>/dev/null); do
        case "$_wp" in ''|*[!0-9]*) continue ;; esac
        if [ -r "/proc/$_wp/cmdline" ] &&
           tr '\0' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q 'wpa_supplicant'; then
            if kill -STOP "$_wp" 2>/dev/null; then
                printf '%s\n' "$_wp" >> "$HB_WPA_PAUSED" 2>/dev/null || true
                _paused="${_paused:+$_paused }$_wp"
            fi
        fi
    done
    if [ -n "$_paused" ]; then
        chmod 600 "$HB_WPA_PAUSED" 2>/dev/null || true
        echo "wifi: paused wpa_supplicant ($_paused)"
    else
        rm -f "$HB_WPA_PAUSED" 2>/dev/null || true
        echo "wifi: no wpa_supplicant to pause"
    fi
}

hb_release_wpa_supplicant() {
    [ -f "$HB_WPA_PAUSED" ] || return 0
    _released=0
    while IFS= read -r _wp; do
        case "$_wp" in ''|*[!0-9]*) continue ;; esac
        if [ -r "/proc/$_wp/cmdline" ] &&
           tr '\0' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q 'wpa_supplicant'; then
            kill -CONT "$_wp" 2>/dev/null || true
            sleep 0.1
            kill -TERM "$_wp" 2>/dev/null || true
            sleep 0.2
            kill -KILL "$_wp" 2>/dev/null || true
            _released=1
        fi
    done < "$HB_WPA_PAUSED"
    rm -f "$HB_WPA_PAUSED" 2>/dev/null || true
    [ "$_released" = 1 ] && echo "wifi: released paused wpa_supplicant"
    return 0
}

# Keep the telephony app processes out of the /system and /apps cgroups and
# frozen so stopping host zygote does not tear down the cellular PDN. The
# frozen processes are killed on return before HyperOS restarts cleanly.
hb_freeze_telephony() {
    rm -f "$HB_TELEPHONY_FROZEN" 2>/dev/null || true
    _frozen=""
    for _tn in com.android.phone com.qti.phone; do
        for _tp in $(pidof "$_tn" 2>/dev/null); do
            case "$_tp" in ''|*[!0-9]*) continue ;; esac
            if [ -r "/proc/$_tp/cmdline" ] &&
               tr '\0' ' ' < "/proc/$_tp/cmdline" 2>/dev/null | grep -q "$_tn"; then
                if [ -w /sys/fs/cgroup/cgroup.procs ]; then
                    echo "$_tp" > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
                fi
                if kill -STOP "$_tp" 2>/dev/null; then
                    printf '%s\n' "$_tp" >> "$HB_TELEPHONY_FROZEN" 2>/dev/null || true
                    _frozen="${_frozen:+$_frozen }$_tp($_tn)"
                fi
            fi
        done
    done
    if [ -n "$_frozen" ]; then
        chmod 600 "$HB_TELEPHONY_FROZEN" 2>/dev/null || true
        echo "telephony: froze $_frozen to preserve cellular PDN"
    else
        rm -f "$HB_TELEPHONY_FROZEN" 2>/dev/null || true
        echo "telephony: no phone/qti.phone process to freeze"
    fi
}

hb_release_telephony() {
    [ -f "$HB_TELEPHONY_FROZEN" ] || return 0
    while IFS= read -r _tp; do
        case "$_tp" in ''|*[!0-9]*) continue ;; esac
        if [ -r "/proc/$_tp/cmdline" ] &&
           tr '\0' ' ' < "/proc/$_tp/cmdline" 2>/dev/null | grep -qE 'com\.android\.phone|com\.qti\.phone'; then
            kill -KILL "$_tp" 2>/dev/null || true
        fi
    done < "$HB_TELEPHONY_FROZEN"
    rm -f "$HB_TELEPHONY_FROZEN" 2>/dev/null || true
    echo "telephony: released frozen com.android.phone"
    return 0
}

hb_find_composer() {
    for c in vendor.qti.hardware.display.composer vendor.hwcomposer-3; do
        [ -n "$(getprop "init.svc.$c" 2>/dev/null)" ] && { echo "$c"; return 0; }
    done
    getprop 2>/dev/null | sed -n 's/^\[init\.svc\.\([^]]*\)\]: \[running\]$/\1/p' |
        grep -m1 -E 'hwcomposer|display\.composer|graphics\.composer'
}

# Restart HyperOS display and framework in the order HyperLinux validated:
# composer -> SurfaceFlinger -> zygote onrestart services (netd, wificond,
# media, ...) -> volatile RescueParty reset -> zygote. Frozen wpa_supplicant
# and telephony processes are released first.
hb_start_host_ui() {
    hb_release_wpa_supplicant
    hb_release_telephony
    hb_reset_crashrecovery
    _composer=$(hb_find_composer)
    echo "starting HyperOS display/framework services"
    if [ -n "$_composer" ]; then
        setprop ctl.start "$_composer" 2>/dev/null || true
        _i=0
        while [ "$_i" -lt 50 ] && [ "$(getprop "init.svc.$_composer" 2>/dev/null)" != running ]; do
            sleep 0.2; _i=$((_i + 1))
        done
    fi
    sleep 1
    setprop ctl.start surfaceflinger 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 50 ]; do
        if [ "$(getprop init.svc.surfaceflinger 2>/dev/null)" = running ] &&
           pidof surfaceflinger >/dev/null 2>&1; then
            break
        fi
        sleep 0.2; _i=$((_i + 1))
    done
    sleep 1
    echo "restarting init services from zygote's onrestart (netd, wificond, media, ...)"
    for _svc in audioserver cameraserver media; do
        setprop ctl.restart "$_svc" 2>/dev/null || true
    done
    if [ "$(getprop init.svc.media.tuner 2>/dev/null)" = running ]; then
        setprop ctl.restart media.tuner 2>/dev/null || true
    fi
    setprop ctl.restart netd 2>/dev/null || true
    setprop ctl.restart wificond 2>/dev/null || true
    setprop ctl.restart vendor.ipacm 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 50 ] && [ "$(getprop init.svc.netd 2>/dev/null)" != running ]; do
        sleep 0.2; _i=$((_i + 1))
    done
    sleep 0.5
    hb_reset_crashrecovery
    if [ "$(getprop init.svc.vendor.bluetooth-aidl-qti 2>/dev/null)" != running ]; then
        setprop ctl.start vendor.bluetooth-aidl-qti 2>/dev/null || true
    fi
    if [ "$(getprop init.svc.vendor.camera-provider 2>/dev/null)" != running ]; then
        setprop ctl.start vendor.camera-provider 2>/dev/null || true
    fi
    setprop ctl.start zygote 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 50 ] && [ "$(getprop init.svc.zygote 2>/dev/null)" != running ]; do
        sleep 0.2; _i=$((_i + 1))
    done
    hb_wake_unlock
}

# Clean up switching helpers left behind by a supervisor that died before its
# normal restore path ran. Only touches our own recorded processes/state.
hb_cleanup_stale_switching() {
    if [ -f "$HB_HANKKICK_PID" ]; then
        _hk=$(tr -d ' \t\r\n' < "$HB_HANKKICK_PID" 2>/dev/null || true)
        case "$_hk" in
            ''|*[!0-9]*) ;;
            *)
                if [ -r "/proc/$_hk/cmdline" ] &&
                   tr '\0' ' ' < "/proc/$_hk/cmdline" 2>/dev/null | grep -qE 'hb_hang_kick|hyperlinux-hang-kick'; then
                    kill "$_hk" 2>/dev/null || true
                fi
                ;;
        esac
        rm -f "$HB_HANKKICK_PID" 2>/dev/null || true
    fi
    if [ -f "$HB_CHORD_PID" ]; then
        _cp=$(tr -d ' \t\r\n' < "$HB_CHORD_PID" 2>/dev/null || true)
        case "$_cp" in
            ''|*[!0-9]*) ;;
            *)
                if [ -r "/proc/$_cp/cmdline" ] &&
                   tr '\0' ' ' < "/proc/$_cp/cmdline" 2>/dev/null | grep -qE 'hb_return_chord|hyperlinux-return-chord'; then
                    kill "$_cp" 2>/dev/null || true
                fi
                ;;
        esac
        rm -f "$HB_CHORD_PID" 2>/dev/null || true
    fi
    hb_release_wpa_supplicant
    hb_release_telephony
    rm -f "$HB_W/key_up" "$HB_W/key_down" 2>/dev/null || true
}
