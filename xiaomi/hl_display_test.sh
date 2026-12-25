#!/system/bin/sh
# First screen handover: stops HyperOS's UI, shows the Android 17 boot
# animation for 20 s from the guest SurfaceFlinger, then restarts HyperOS.
# Reboots the phone if HyperOS is not back within 4 minutes of the start.
#   su -c sh /sdcard/Download/hl_display_test.sh dry   (changes nothing)
#   su -c sh /sdcard/Download/hl_display_test.sh go
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
R=$W/rootfs
P=$W/binderfs
LOG=$W/display.log
FLAG=$W/switch_active
OUT=/sdcard/Download/hl_display_test.txt
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }

case "$1" in
dry|go)
    # Run from /data: /sdcard disappears when the HyperOS framework stops.
    [ -f $W/system.img ] && [ -f /sdcard/Download/hb_bridge ] || { echo "Need hb_bridge in Download and $W/system.img"; exit 1; }
    grep -qa android.hardware.biometrics. /sdcard/Download/hb_bridge || { echo "Old hb_bridge: download the newest one"; exit 1; }
    cp /sdcard/Download/hb_bridge $W/hb_bridge && chmod 755 $W/hb_bridge && cp "$0" $W/display.sh || exit 1
    rm -f $LOG
    if [ "$1" = dry ]; then
        echo "Dry run (a few minutes)..."
        "$BB" unshare -m --propagation private "$BB" sh $W/display.sh --inside dry > $LOG 2>&1
        cp $LOG $OUT
        grep "^RESULT" $OUT; echo "Saved: $OUT"
    else
        echo "Starting. This terminal will close; wait for HyperOS to come back."
        "$BB" setsid "$BB" sh $W/display.sh --detached </dev/null > $LOG 2>&1 &
    fi
    exit 0
    ;;
--detached)
    # Leave the app's cgroup so restarting the framework does not kill us.
    echo $$ > /sys/fs/cgroup/cgroup.procs
    sleep 3
    touch $FLAG
    "$BB" setsid "$BB" sh -c "sleep 240; [ -f $FLAG ] && { echo 'deadman reboot' >> $LOG; sync; reboot; sleep 30; echo b > /proc/sysrq-trigger; }" </dev/null >/dev/null 2>&1 &
    "$BB" unshare -m --propagation private "$BB" sh $W/display.sh --inside go
    # Backstop in case the inner script died before restoring.
    for s in surfaceflinger zygote; do setprop ctl.start $s; done
    i=0
    while [ $i -lt 45 ]; do
        sleep 2; i=$((i + 1))
        pidof system_server >/dev/null && timeout 3 service check activity 2>/dev/null | grep -q ": found" && break
    done
    sleep 15
    if pidof system_server >/dev/null && [ -d /sdcard/Download ]; then
        rm -f $FLAG
        echo "RESULT: HyperOS restarted" >> $LOG
        cp $LOG $OUT
    else
        echo "RESULT: HyperOS not back, waiting for deadman reboot" >> $LOG
    fi
    exit 0
    ;;
--inside) MODE=$2 ;;
*) echo "Usage: su -c sh $0 dry|go"; exit 1 ;;
esac

BR= SM= SF= AN= HOLD= STOPPED=
restore() {
    for p in $AN $SF $BR $SM; do kill -9 $p 2>/dev/null; done
    AN= SF= BR= SM=
    if [ -n "$STOPPED" ]; then
        STOPPED=
        [ -n "$HOLD" ] && kill $HOLD 2>/dev/null
        for s in surfaceflinger zygote; do setprop ctl.start $s; done
        echo hl_test > /sys/power/wake_unlock
        echo "$(date +%T) HyperOS services started"
    fi
}
finish() {
    restore
    umount -l $R 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    rm -rf $W/bridge_ready $W/payload
}
trap finish EXIT
trap 'exit 1' INT TERM
die() { echo "RESULT: $1"; exit 1; }

# 1. Everything slow happens while HyperOS is still running.
mkdir -p $R $P $W/payload
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || die "rootfs mount failed"
mount -t tmpfs tmpfs $R/apex
for f in $R/system/apex/*; do
    n=$(basename "$f"); n=${n%.capex}; n=${n%.apex}
    img=$W/payload/$n.img
    case "$f" in
        *.capex) "$BB" unzip -p "$f" original_apex > $W/payload/o.apex && "$BB" unzip -p $W/payload/o.apex apex_payload.img > $img ;;
        *) "$BB" unzip -p "$f" apex_payload.img > $img ;;
    esac
    chcon u:object_r:ksu_file:s0 $img
    mkdir -p $R/apex/$n
    mount -o ro,loop $img $R/apex/$n || die "apex $n failed"
done
mount -t tmpfs tmpfs $R/data
mount --bind /proc $R/proc
mount --bind /sys $R/sys
mount --rbind /linkerconfig $R/linkerconfig
for d in vendor odm vendor_dlkm; do mount --bind /$d $R/$d; done
[ -x $R/system/bin/surfaceflinger ] && [ -x $R/system/bin/bootanimation ] || die "guest binaries missing"
"$BB" chroot $R /system/bin/linker64 --list /system/bin/surfaceflinger > /dev/null || die "guest surfaceflinger does not link"
[ "$MODE" = dry ] && { echo "RESULT: dry run ok"; exit 0; }

# 2. Stop HyperOS's UI.
since=$(date "+%m-%d %H:%M:%S.000")
echo hl_test > /sys/power/wake_lock
STOPPED=1
for s in zygote surfaceflinger; do setprop ctl.stop $s; done
"$BB" sh -c 'while true; do for s in zygote surfaceflinger; do [ "$(getprop init.svc.$s)" = running ] && setprop ctl.stop $s; done; sleep 1; done' &
HOLD=$!
sleep 4
echo "$(date +%T) HyperOS UI stopped"

# 3. Private binder registry, bridge, guest display.
mount -t binder binder $P || die "binderfs failed"
chmod 666 $P/binder $P/hwbinder $P/vndbinder
$W/hb_bridge /dev/binderfs/binder $P/binder $W/bridge_ready > $W/bridge.log 2>&1 &
BR=$!
sleep 0.5
for d in binder hwbinder vndbinder; do mount --bind $P/$d /dev/binderfs/$d || die "bind $d failed"; done
/system/bin/servicemanager > $W/sm.log 2>&1 &
SM=$!
i=0
while [ ! -f $W/bridge_ready ] && kill -0 $BR 2>/dev/null && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
[ -f $W/bridge_ready ] || die "bridge not ready"
mount --rbind /dev $R/dev
mount -t tmpfs tmpfs $R/dev/socket
touch $R/dev/socket/logdw && mount --bind /dev/socket/logdw $R/dev/socket/logdw
export ANDROID_ROOT=/system ANDROID_DATA=/data
"$BB" chroot $R /system/bin/surfaceflinger > /dev/null 2>&1 &
SF=$!
sleep 5
setprop service.bootanim.exit 0
"$BB" chroot $R /system/bin/bootanimation > $W/anim.log 2>&1 &
AN=$!
sleep 20
kill -0 $SF 2>/dev/null && echo "guest surfaceflinger: running" || echo "guest surfaceflinger: EXITED"
kill -0 $AN 2>/dev/null && echo "guest bootanimation: running" || echo "guest bootanimation: EXITED"

# 4. Back to HyperOS, then collect logs.
restore
echo "=== bridge ==="; grep -E "sync:|READY|fail|died|REFUSED" $W/bridge.log | tail -n 20
echo "=== logcat ==="
timeout 10 logcat -d -T "$since" 2>/dev/null | grep -E "SurfaceFlinger|BootAnimation|bootanim|composer|RenderEngine|gralloc|linker|DEBUG|libc " | tail -n 150
