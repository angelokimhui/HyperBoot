# HyperBoot shared paths and helpers. Sourced by hb_switch.sh and hb_return.sh.
HB_W=/data/local/tmp/hyperboot
HB_R=$HB_W/rootfs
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

hb_start_host_ui() {
    for s in surfaceflinger zygote; do
        setprop ctl.start "$s" 2>/dev/null
    done
}

hb_wake_lock() {
    echo hyperboot > /sys/power/wake_lock 2>/dev/null
}

hb_wake_unlock() {
    echo hyperboot > /sys/power/wake_unlock 2>/dev/null
}
