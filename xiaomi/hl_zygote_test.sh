#!/system/bin/sh
# Starts the Android 17 zygote only as far as class and resource preload, while
# HyperOS keeps running. No system_server, no app forks, no screen switch.
# Zygote gets no socket on purpose, so it exits once preload is done.
# Needs the newest hb_bridge in Download and system.img from hl_gsi_check.sh.
# Run: su -c sh /sdcard/Download/hl_zygote_test.sh
OUT=/sdcard/Download/hl_zygote_test.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
SRC=/sdcard/Download/hb_bridge
R=$W/rootfs
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
if [ "$1" != "--inside" ]; then
    [ -f $SRC ] && [ -f $W/system.img ] || { echo "Need hb_bridge in Download and $W/system.img"; exit 1; }
    for m in REFUSED android.hardware.biometrics.; do
        grep -qa "$m" $SRC || { echo "Old hb_bridge: download the newest one"; exit 1; }
    done
    cp $SRC $W/hb_bridge && chmod 755 $W/hb_bridge || exit 1
    echo "Testing (a few minutes)..."
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    grep -E "^(RESULT|guest|FAIL)" "$OUT"
    echo "Saved: $OUT"
    exit 0
fi
P=$W/binderfs
BR= SM= ZY=
cleanup() {
    for p in $ZY $BR $SM; do kill -9 $p 2>/dev/null; done
    sleep 1
    umount -l $R 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    rm -rf $W/bridge_ready $W/payload
}
trap cleanup EXIT
trap 'exit 1' INT TERM
die() { echo "RESULT: $1"; exit 1; }

# Private binder registry, so the guest never talks to HyperOS's directly.
mkdir -p $P
rm -f $W/bridge_ready
mount -t binder binder $P || die "binderfs failed"
chmod 666 $P/binder $P/hwbinder $P/vndbinder
$W/hb_bridge /dev/binderfs/binder $P/binder $W/bridge_ready > $W/bridge.log 2>&1 &
BR=$!
sleep 0.5
for d in binder hwbinder vndbinder; do mount --bind $P/$d /dev/binderfs/$d || die "bind $d failed"; done
/system/bin/servicemanager > $W/sm.log 2>&1 &
SM=$!
i=0
while [ ! -f $W/bridge_ready ] && kill -0 $BR 2>/dev/null && [ $i -lt 90 ]; do sleep 0.5; i=$((i + 1)); done
[ -f $W/bridge_ready ] || die "bridge not ready"

# Guest rootfs
mkdir -p $R $W/payload
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || die "rootfs mount failed"
mount -t tmpfs tmpfs $R/apex
# Mount each APEX under the module name in its manifest, not its file name:
# the classpaths refer to /apex/<module name>.
for f in $R/system/apex/* $R/system/system_ext/apex/*; do
    [ -f "$f" ] || continue
    len=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -tu1 -j1 -N1 | tr -d ' ')
    n=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" dd bs=1 skip=2 count=${len:-0} 2>/dev/null)
    [ -n "$n" ] || { echo "FAIL: no module name in ${f##*/}"; continue; }
    img=$W/payload/$n.img
    case "$f" in
        *.capex) "$BB" unzip -p "$f" original_apex > $W/payload/o.apex && "$BB" unzip -p $W/payload/o.apex apex_payload.img > $img ;;
        *) "$BB" unzip -p "$f" apex_payload.img > $img ;;
    esac
    chcon u:object_r:ksu_file:s0 $img
    mkdir -p $R/apex/$n
    mount -o ro,loop $img $R/apex/$n || echo "FAIL: apex $n"
done
mount -t tmpfs tmpfs $R/data
mkdir -p $R/data/dalvik-cache/arm64
mount --rbind /dev $R/dev
# Hide HyperOS sockets (including property_service) from the guest; keep logging.
mount -t tmpfs tmpfs $R/dev/socket
touch $R/dev/socket/logdw && mount --bind /dev/socket/logdw $R/dev/socket/logdw
mount --bind /proc $R/proc
mount --bind /sys $R/sys
mount --rbind /linkerconfig $R/linkerconfig
for d in vendor odm vendor_dlkm; do [ -d /$d ] && mount --bind /$d $R/$d; done

export ANDROID_ROOT=/system ANDROID_DATA=/data ANDROID_STORAGE=/storage
export ANDROID_ART_ROOT=/apex/com.android.art ANDROID_I18N_ROOT=/apex/com.android.i18n
export ANDROID_TZDATA_ROOT=/apex/com.android.tzdata

# The shell has HyperOS's classpaths. Replace them with the guest's own.
unset BOOTCLASSPATH DEX2OATBOOTCLASSPATH SYSTEMSERVERCLASSPATH STANDALONE_SYSTEMSERVER_JARS
"$BB" chroot $R /apex/com.android.sdkext/bin/derive_classpath /data/classpath || die "derive_classpath failed"
# Lines are "export NAME value" (init's syntax, not shell syntax).
while read -r cmd name value; do
    [ "$cmd" = export ] && export "$name=$value"
done < $R/data/classpath
[ -n "$BOOTCLASSPATH" ] || die "empty BOOTCLASSPATH"
echo "guest boot jars: $(echo "$BOOTCLASSPATH" | tr ':' '\n' | wc -l)"
for j in $(echo "$BOOTCLASSPATH" | tr ':' ' '); do [ -f "$R$j" ] || echo "FAIL: missing $j"; done

since=$(date "+%m-%d %H:%M:%S.000")
"$BB" chroot $R /system/bin/app_process64 -Xzygote -Xforcejitzygote /system/bin --zygote --socket-name=zygote > $W/zygote.log 2>&1 &
ZY=$!
i=0
while kill -0 $ZY 2>/dev/null && [ $i -lt 120 ]; do sleep 1; i=$((i + 1)); done
kill -0 $ZY 2>/dev/null && echo "guest zygote: still running after ${i}s" || echo "guest zygote: exited after ${i}s"
timeout 15 logcat -d --pid=$ZY -T "$since" > $W/zygote_logcat.txt 2>/dev/null

echo "=== zygote output ==="; tail -n 40 $W/zygote.log
echo "=== logcat ==="; tail -n 120 $W/zygote_logcat.txt
echo "=== denials ==="; dmesg | grep -E "avc:.*(app_process|zygote|hl_a17)" | tail -n 15
echo "=== bridge ==="; grep -E "REFUSED|fail|died" $W/bridge.log | tail -n 10
if grep -qE "preloaded [0-9]+ classes" $W/zygote_logcat.txt; then
    echo "RESULT: class preload done"
else
    echo "RESULT: preload did not finish"
fi
