#!/system/bin/sh
# Starts the Android 17 keystore2 and gatekeeperd against the bridged secure
# hardware, chrooted in the GSI, while HyperOS keeps running. No screen switch.
# Remove the HyperOS pattern and fingerprints and back up first.
# Needs the newest ol_bridge in Download and system.img from hl_gsi_check.sh.
# Run: su -c sh /sdcard/Download/hl_security_test.sh
OUT=/sdcard/Download/hl_security_test.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
SRC=/sdcard/Download/ol_bridge
R=$W/rootfs
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
if [ "$1" != "--inside" ]; then
    [ -f $SRC ] && [ -f $W/system.img ] || { echo "Need ol_bridge in Download and $W/system.img"; exit 1; }
    for m in REFUSED android.hardware.biometrics.; do
        grep -qa "$m" $SRC || { echo "Old ol_bridge: download the newest one"; exit 1; }
    done
    cp $SRC $W/ol_bridge && chmod 755 $W/ol_bridge || exit 1
    echo "Testing (a few minutes)..."
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    {
        echo "=== HyperOS after test ==="
        for s in android.system.keystore2.IKeystoreService/default android.service.gatekeeper.IGateKeeperService lock_settings; do
            timeout 5 service check $s 2>&1
        done
    } >> "$OUT"
    grep -E "^(RESULT|guest)" "$OUT"
    echo "Saved: $OUT"
    exit 0
fi
P=$W/binderfs
BR= SM= KS= GK=
cleanup() {
    for p in $GK $KS $BR $SM; do kill $p 2>/dev/null; done
    sleep 1
    umount -l $R 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    rm -rf $W/bridge_ready $W/payload
}
trap cleanup EXIT INT TERM
mkdir -p $P
rm -f $W/bridge_ready
mount -t binder binder $P || { echo "RESULT: binderfs failed"; exit 1; }
chmod 666 $P/binder $P/hwbinder $P/vndbinder
$W/ol_bridge /dev/binderfs/binder $P/binder $W/bridge_ready -v > $W/bridge.log 2>&1 &
BR=$!
sleep 0.5
for d in binder hwbinder vndbinder; do
    mount --bind $P/$d /dev/binderfs/$d || { echo "RESULT: bind $d failed"; exit 1; }
done
/system/bin/servicemanager > $W/sm.log 2>&1 &
SM=$!
i=0
while [ ! -f $W/bridge_ready ] && kill -0 $BR 2>/dev/null && [ $i -lt 90 ]; do sleep 0.5; i=$((i + 1)); done
ready=no; [ -f $W/bridge_ready ] && ready=yes
[ -f $W/bridge_ready ] || { echo "RESULT: bridge not ready"; tail -n 30 $W/bridge.log; exit 1; }

# Guest rootfs
mkdir -p $R $W/payload
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || { echo "RESULT: rootfs mount failed"; exit 1; }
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
    mount -o ro,loop $img $R/apex/$n || echo "apex failed: $n"
done
mount -t tmpfs tmpfs $R/data
mount --rbind /dev $R/dev
# Hide HyperOS sockets (including property_service) from the guest; keep logging.
mount -t tmpfs tmpfs $R/dev/socket
touch $R/dev/socket/logdw && mount --bind /dev/socket/logdw $R/dev/socket/logdw
mount --bind /proc $R/proc
mount --bind /sys $R/sys
mount --rbind /linkerconfig $R/linkerconfig
mount --bind /vendor $R/vendor
mkdir -p $R/data/misc/keystore $R/data/misc/gatekeeper
# Without this marker gatekeeperd treats the start as a cold boot and asks the
# secure hardware to delete all users. The bridge refuses that call too.
touch $R/data/misc/gatekeeper/.coldboot

export ANDROID_ROOT=/system ANDROID_DATA=/data
since=$(date "+%m-%d %H:%M:%S.000")
"$BB" chroot $R /system/bin/keystore2 /data/misc/keystore > $W/keystore2.log 2>&1 &
KS=$!
sleep 3
"$BB" chroot $R /system/bin/gatekeeperd /data/misc/gatekeeper > $W/gatekeeperd.log 2>&1 &
GK=$!
sleep 8
for x in keystore2:$KS gatekeeperd:$GK; do
    if kill -0 ${x#*:} 2>/dev/null; then echo "guest ${x%:*}: running"; else echo "guest ${x%:*}: EXITED"; fi
done
for s in android.system.keystore2.IKeystoreService/default android.security.authorization android.service.gatekeeper.IGateKeeperService; do
    echo "guest $(timeout 5 service check $s 2>&1 | tail -n 1)"
done
echo "=== keystore2 output ==="; tail -n 30 $W/keystore2.log
echo "=== gatekeeperd output ==="; tail -n 30 $W/gatekeeperd.log
echo "=== bridge ==="; grep -E "REFUSED|READY|sync:|fail|died" $W/bridge.log | tail -n 20
echo "=== logcat ==="
timeout 10 logcat -d -T "$since" 2>/dev/null | grep -iE "keystore|gatekeeper|keymint|linker|sharedsecret" | tail -n 80
echo "RESULT: finished"
