#!/system/bin/sh
# Combined screen handover + guest system_server test for Xiaomi 15 (dada).
# Stops HyperOS's UI, restarts the vendor display composer via stop/start
# (private-namespace style, avoiding onrestart reviving host SurfaceFlinger), starts guest
# SurfaceFlinger, then starts guest zygote to fork system_server past
# DisplayManagerService. Restarts HyperOS afterwards (deadman reboot after 4m).
#   su -c sh /sdcard/Download/hl_boot_test.sh dry   (changes nothing)
#   su -c sh /sdcard/Download/hl_boot_test.sh daemons (installd/aconfigd only,
#       HyperOS UI stays up)
#   su -c sh /sdcard/Download/hl_boot_test.sh go
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
R=$W/rootfs
P=$W/binderfs
SRC=/sdcard/Download/hb_bridge
ZSRC=/sdcard/Download/zygote_exec
PSRC=/sdcard/Download/propd
LOG=$W/boot_test.log
FLAG=$W/switch_active
OUT=/sdcard/Download/hl_boot_test.txt
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }

check_target() {
    device=$(getprop ro.product.device 2>/dev/null)
    hyper=$(getprop ro.mi.os.version.name 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.miui.ui.version.name 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.mi.os.version.code 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.mi.os.version.incremental 2>/dev/null)
    [ "$device" = dada ] && [ -n "$hyper" ] || {
        echo "Refusing: this test targets Xiaomi 15 (dada) running HyperOS; found device '$device', HyperOS '$hyper'."
        exit 1
    }
}

case "$1" in
dry|daemons|go)
    check_target
    # Run from /data: /sdcard disappears when the HyperOS framework stops.
    [ -f $SRC ] && [ -f $ZSRC ] && [ -f $PSRC ] && [ -f $W/system.img ] || {
        echo "Need hb_bridge, zygote_exec and propd in Download and $W/system.img"
        exit 1
    }
    for m in REFUSED android.hardware.biometrics. HAL-only IApexService android.os.IVold android.net.INetd '(netd stub)' '(dnsresolver stub)' '(audio stub)'; do
        grep -qa "$m" $SRC || { echo "Old hb_bridge: download the newest one"; exit 1; }
    done
    cp $SRC $W/hb_bridge && chmod 755 $W/hb_bridge || exit 1
    cp $ZSRC $W/zygote_exec && chmod 755 $W/zygote_exec || exit 1
    cp $PSRC $W/propd && chmod 755 $W/propd || exit 1
    cp "$0" $W/boot_test.sh && chmod 755 $W/boot_test.sh || exit 1
    rm -f $LOG
    if [ "$1" != go ]; then
        echo "Target: Xiaomi 15 ($device), HyperOS $hyper. $1 run (no UI stop)..."
        "$BB" unshare -m --propagation private "$BB" sh $W/boot_test.sh --inside "$1" > $LOG 2>&1
        cp $LOG $OUT
        grep -E "^(RESULT|FAIL|propd|guest|composer|derive_classpath|installd|servicemanager)" $OUT
        echo "Saved: $OUT"
    else
        echo "Target: Xiaomi 15 ($device), HyperOS $hyper. Starting handover test."
        echo "This terminal will close; wait for HyperOS to come back (deadman reboot at 4 min)."
        "$BB" setsid "$BB" sh $W/boot_test.sh --detached </dev/null > $LOG 2>&1 &
    fi
    exit 0
    ;;
--detached)
    # Leave the app's cgroup so restarting the framework does not kill us.
    echo $$ > /sys/fs/cgroup/cgroup.procs
    sleep 3
    touch $FLAG
    "$BB" setsid "$BB" sh -c "sleep 240; [ -f $FLAG ] && { echo 'deadman reboot' >> $LOG; sync; reboot; sleep 30; echo b > /proc/sysrq-trigger; }" </dev/null >/dev/null 2>&1 &
    "$BB" unshare -m --propagation private "$BB" sh $W/boot_test.sh --inside go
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
*) echo "Usage: su -c sh $0 dry|daemons|go"; exit 1 ;;
esac

BR= SM= SF= AN= ZY= SS= KS= GK= CS= PD= HOLD= STOPPED=
killtree() {
    for c in $(cat /proc/$1/task/$1/children 2>/dev/null); do killtree $c; done
    kill -9 $1 2>/dev/null
}
restore() {
    [ -n "$ZY" ] && killtree $ZY
    [ -n "$SS" ] && kill -9 $SS 2>/dev/null
    for p in $AN $SF $CS $GK $KS $PD $SM $BR; do kill -9 $p 2>/dev/null; done
    ZY= SS= AN= SF= CS= GK= KS= PD= SM= BR=
    if [ -n "$STOPPED" ]; then
        STOPPED=
        [ -n "$HOLD" ] && kill $HOLD 2>/dev/null
        HOLD=
        for s in surfaceflinger zygote; do setprop ctl.start $s; done
        echo hl_test > /sys/power/wake_unlock
        echo "$(date +%T) HyperOS services started"
    fi
}
finish() {
    restore
    sleep 1
    umount -l $R 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    umount -l $W/host_binder 2>/dev/null; rm -f $W/host_binder
    rm -rf $W/bridge_ready $W/payload $W/capex $W/apex.list $W/zygote_exec $W/propd
}
trap finish EXIT
trap 'exit 1' INT TERM
die() { echo "RESULT: $1"; exit 1; }
echo "script: xiaomi/hl_boot_test.sh ($MODE: composer stop/start + guest SF + zygote + system_server + private namespace mounts)"

# 1. Prepare rootfs and APEX list while HyperOS is still running.
mkdir -p $R $P $W/payload
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || die "rootfs mount failed"
mount -t tmpfs tmpfs $R/apex
rm -rf $W/apex.list $W/capex; mkdir -p $W/capex
for f in $R/system/apex/* $R/system/system_ext/apex/*; do
    [ -f "$f" ] || continue
    len=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -tu1 -j1 -N1 | tr -d ' ')
    n=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" dd bs=1 skip=2 count=${len:-0} 2>/dev/null)
    [ -n "$n" ] || { echo "FAIL: no module name in ${f##*/}"; continue; }
    img=$W/payload/$n.img
    pre=${f#$R}
    case "$f" in
        *.capex) "$BB" unzip -p "$f" original_apex > $W/capex/$n.apex && "$BB" unzip -p $W/capex/$n.apex apex_payload.img > $img
            path=/data/apex/decompressed/$n.apex ;;
        *) "$BB" unzip -p "$f" apex_payload.img > $img
            path=$pre ;;
    esac
    ver=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -v -tu1 | tr -s ' \n' '\n' | "$BB" awk 'NF{b[++c]=$1} END{i=3+b[2]; v=0; m=1; if(b[i]==16){do{i++; v+=(b[i]%128)*m; m*=128}while(b[i]>=128)} printf "%.0f", v}')
    echo "$n|$path|${ver:-0}|$pre" >> $W/apex.list
    chcon u:object_r:ksu_file:s0 $img
    mkdir -p $R/apex/$n
    mount -o ro,loop $img $R/apex/$n || echo "FAIL: apex $n"
done

# Fresh guest /data skeleton.
mount -t tmpfs tmpfs $R/data
mkdir -p $R/data/apex/decompressed $R/data/apex/active
cp $W/capex/*.apex $R/data/apex/decompressed/ 2>/dev/null
chmod 644 $R/data/apex/decompressed/*.apex 2>/dev/null
{
    echo '<?xml version="1.0" encoding="utf-8"?>'
    echo '<apex-info-list>'
    while IFS='|' read -r n path ver pre; do
        [ -n "$pre" ] || pre=$path
        part=SYSTEM; case "$pre" in /system/system_ext/*) part=SYSTEM_EXT ;; esac
        echo "  <apex-info moduleName=\"$n\" modulePath=\"$path\" preinstalledModulePath=\"$pre\" versionCode=\"$ver\" versionName=\"\" isFactory=\"true\" isActive=\"true\" lastUpdateMillis=\"0\" provideSharedApexLibs=\"false\" partition=\"$part\" />"
    done < $W/apex.list
    echo '</apex-info-list>'
} > $R/apex/apex-info-list.xml
chmod 644 $R/apex/apex-info-list.xml
mkdir -p $R/data/dalvik-cache/arm64 $R/data/system/users/0 \
    $R/data/system_de/0 $R/data/system_ce/0 $R/data/user/0 $R/data/user_de/0 \
    $R/data/misc/user/0 $R/data/misc_de/0 $R/data/misc_ce/0 \
    $R/data/misc/profiles/cur/0 $R/data/misc/profiles/ref/0 \
    $R/data/misc/keystore $R/data/misc/gatekeeper $R/data/misc/credstore \
    $R/data/misc/bluedroid $R/data/misc/bluetooth \
    $R/data/misc/surfaceflinger $R/data/misc/installd $R/data/misc/profman \
    $R/data/misc/adb \
    $R/data/media/obb $R/data/app-private $R/data/app-ephemeral $R/data/app-asec \
    $R/data/app-staging $R/data/app-lib \
    $R/data/misc_ce/0/storaged $R/data/misc_de/0/storaged $R/data/misc/storaged \
    $R/data/anr $R/data/app $R/data/data $R/data/local/tmp \
    $R/data/media/0/Android $R/data/media/0/Download \
    $R/data/resource-cache $R/data/rollback $R/data/incremental
touch $R/data/misc/gatekeeper/.coldboot
cp $W/zygote_exec $R/data/zygote_exec && chmod 755 $R/data/zygote_exec || die "missing zygote_exec"
"$BB" chcon -R u:object_r:system_data_file:s0 $R/data 2>/dev/null || true
chmod 0771 $R/data
chmod -R 777 $R/data/user $R/data/user_de $R/data/misc $R/data/misc_de $R/data/misc_ce \
    $R/data/system $R/data/system_de $R/data/system_ce $R/data/anr $R/data/data \
    $R/data/local/tmp $R/data/app $R/data/media $R/data/resource-cache 2>/dev/null || true
chown -R 1000:1000 $R/data/system $R/data/system_de $R/data/system_ce \
    $R/data/user $R/data/user_de $R/data/misc $R/data/misc_de $R/data/misc_ce 2>/dev/null || true
chown -R 1023:1023 $R/data/media 2>/dev/null || true
chown 1000:1000 $R/data/misc/surfaceflinger 2>/dev/null || true
chmod 0700 $R/data/misc/surfaceflinger 2>/dev/null || true
mkdir -p $R/data/misc/adb
chown 1000:2000 $R/data/misc/adb
chmod 2750 $R/data/misc/adb
"$BB" chcon -R u:object_r:adb_keys_file:s0 $R/data/misc/adb 2>/dev/null || true

# Private /metadata for aconfig storage. HyperOS's /metadata is never used.
mount -t tmpfs tmpfs $R/metadata || die "cannot mount private /metadata"

mount --bind /proc $R/proc
mount --bind /dev/null $R/proc/sysrq-trigger 2>/dev/null || die "could not hide /proc/sysrq-trigger"
mount --bind /sys $R/sys
mount --rbind /linkerconfig $R/linkerconfig
for d in vendor odm vendor_dlkm; do [ -d /$d ] && mount --bind /$d $R/$d; done

[ -x $R/system/bin/surfaceflinger ] && [ -x $R/system/bin/bootanimation ] || die "guest display binaries missing"
"$BB" chroot $R /system/bin/linker64 --list /system/bin/surfaceflinger > /dev/null || die "guest surfaceflinger does not link"

COMPOSER_SVC=""
for c in vendor.qti.hardware.display.composer vendor.hwcomposer-3; do
    [ -n "$(getprop init.svc.$c)" ] && { COMPOSER_SVC=$c; break; }
done
[ -n "$COMPOSER_SVC" ] || COMPOSER_SVC=$(getprop | "$BB" sed -n 's/^\[init\.svc\.\([^]]*\)\]: \[running\]$/\1/p' | "$BB" grep -m1 -E 'hwcomposer|display\.composer|graphics\.composer')
echo "composer service: ${COMPOSER_SVC:-none found}"

if [ "$MODE" = dry ]; then
    echo "guest apexes: $(wc -l < $W/apex.list)"
    echo "RESULT: dry run ok"
    exit 0
fi

# 2. Stop HyperOS's UI and restart vendor display composer cleanly (stop/start).
since=$(date "+%m-%d %H:%M:%S.000")
host_ss=$(pidof system_server 2>/dev/null)
if [ "$MODE" = go ]; then
echo hl_test > /sys/power/wake_lock
STOPPED=1
for s in zygote surfaceflinger; do setprop ctl.stop $s; done
"$BB" sh -c 'while true; do for s in zygote surfaceflinger; do [ "$(getprop init.svc.$s)" = running ] && setprop ctl.stop $s; done; sleep 1; done' &
HOLD=$!
sleep 4
if [ -n "$COMPOSER_SVC" ]; then
    setprop ctl.stop "$COMPOSER_SVC"
    i=0
    while [ $i -lt 30 ] && [ "$(getprop init.svc.$COMPOSER_SVC)" != stopped ]; do i=$((i + 1)); sleep 0.1; done
    echo "composer stopped after $((i * 100)) ms"
    setprop ctl.start "$COMPOSER_SVC"
    sleep 0.5
    i=0
    while [ $i -lt 20 ] && ! timeout 2 service check android.hardware.graphics.composer3.IComposer/default 2>/dev/null | grep -q ': found'; do
        i=$((i + 1)); sleep 0.1
    done
    echo "composer restarted after $((5 + i))00 ms"
fi
# Ensure host surfaceflinger did not race back in.
setprop ctl.stop surfaceflinger
i=0
while [ $i -lt 20 ] && pidof surfaceflinger >/dev/null; do
    kill -9 $(pidof surfaceflinger) 2>/dev/null
    i=$((i + 1)); sleep 0.1
done
echo "$(date +%T) HyperOS UI stopped"
fi

# 3. Private binder registry + HAL-only bridge + apexservice.
# Bind /dev into $R AFTER replacing /dev/binderfs/*, because this namespace is
# private and earlier rbinds would keep HyperOS's real binder nodes inside $R.
rm -f $W/bridge_ready
mount -t binder binder $P || die "binderfs failed"
chmod 666 $P/binder $P/hwbinder $P/vndbinder
touch $W/host_binder && mount --bind /dev/binderfs/binder $W/host_binder || die "cannot keep host binder"
for d in binder hwbinder vndbinder; do mount --bind $P/$d /dev/binderfs/$d || die "bind $d failed"; done
mount --rbind /dev $R/dev
mount -t tmpfs tmpfs $R/dev/socket
touch $R/dev/socket/logdw && mount --bind /dev/socket/logdw $R/dev/socket/logdw
if [ "$(stat -c %d:%i $R/dev/binderfs/binder 2>/dev/null)" != "$(stat -c %d:%i $P/binder 2>/dev/null)" ]; then
    die "guest /dev/binderfs/binder does not match private binderfs"
fi
# In its real domain, so the policy lets system_server list services (the
# Watchdog crashes otherwise).
runcon u:r:servicemanager:s0 /system/bin/servicemanager > $W/sm.log 2>&1 &
SM=$!
sleep 1
if ! kill -0 $SM 2>/dev/null; then
    echo "servicemanager: runcon failed: $(tail -n 2 $W/sm.log)"
    /system/bin/servicemanager > $W/sm.log 2>&1 &
    SM=$!
    sleep 1
fi
echo "servicemanager context: $(tr -d '\0' < /proc/$SM/attr/current)"
$W/hb_bridge $W/host_binder $P/binder $W/bridge_ready -hal -apex=$W/apex.list > $W/bridge.log 2>&1 &
BR=$!
i=0
while [ ! -f $W/bridge_ready ] && kill -0 $BR 2>/dev/null && [ $i -lt 90 ]; do sleep 0.5; i=$((i + 1)); done
[ -f $W/bridge_ready ] || die "bridge not ready"

# 4. Guest property service.
$W/propd $R > $W/propd.log 2>&1 &
PD=$!
i=0
while [ ! -S $R/dev/socket/property_service ] && kill -0 $PD 2>/dev/null && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
[ -S $R/dev/socket/property_service ] || { cat $W/propd.log; die "property service not ready"; }
grep "properties (" $W/propd.log

export ANDROID_ROOT=/system ANDROID_DATA=/data ANDROID_STORAGE=/storage
export ANDROID_ART_ROOT=/apex/com.android.art ANDROID_I18N_ROOT=/apex/com.android.i18n
export ANDROID_TZDATA_ROOT=/apex/com.android.tzdata
unset BOOTCLASSPATH DEX2OATBOOTCLASSPATH SYSTEMSERVERCLASSPATH STANDALONE_SYSTEMSERVER_JARS
unset ANDROID_SOCKET_zygote ANDROID_SOCKET_usap_pool_primary
DERIVE_ARGS=""
DV_CODE=$(sed -n 's/^ro.build.version.codename=//p' $R/system/build.prop 2>/dev/null | tail -n 1)
DV_SDK=$(sed -n 's/^ro.build.version.sdk=//p' $R/system/build.prop 2>/dev/null | tail -n 1)
DV_KNOWN=$(sed -n 's/^ro.build.version.known_codenames=//p' $R/system/build.prop 2>/dev/null | tail -n 1)
if [ -n "$DV_CODE" ] && [ "$DV_CODE" != REL ] && [ -n "$DV_SDK" ] && [ -n "$DV_KNOWN" ]; then
    DERIVE_ARGS="--override-device-sdk-version=$DV_SDK --override-device-codename=$DV_CODE --override-device-known-codenames=$DV_KNOWN"
    echo "derive_classpath: preview image overrides (SDK $DV_SDK, codename $DV_CODE)"
fi
# shellcheck disable=SC2086
"$BB" chroot $R /apex/com.android.sdkext/bin/derive_classpath $DERIVE_ARGS /data/classpath || die "derive_classpath failed"
while read -r cmd name value; do
    [ "$cmd" = export ] && export "$name=$value"
done < $R/data/classpath
[ -n "$BOOTCLASSPATH" ] || die "empty BOOTCLASSPATH"

# 5. Guest security daemons.
if [ "$MODE" = go ]; then
"$BB" chroot $R /system/bin/keystore2 /data/misc/keystore > $W/keystore2.log 2>&1 &
KS=$!
sleep 2
"$BB" chroot $R /system/bin/gatekeeperd /data/misc/gatekeeper > $W/gatekeeperd.log 2>&1 &
GK=$!
if [ -x $R/system/bin/credstore ]; then
    "$BB" chroot $R /system/bin/credstore /data/misc/credstore > $W/credstore.log 2>&1 &
    CS=$!
fi
sleep 1

# 6. Guest SurfaceFlinger + boot animation.
"$BB" chroot $R /system/bin/surfaceflinger > /dev/null 2>&1 &
SF=$!
i=0
while [ $i -lt 30 ] && kill -0 $SF 2>/dev/null; do
    timeout 2 service check SurfaceFlingerAIDL 2>/dev/null | grep -q ': found' && break
    sleep 0.5; i=$((i + 1))
done
if kill -0 $SF 2>/dev/null; then
    echo "guest surfaceflinger: running (pid $SF, wait $((i * 500)) ms)"
else
    echo "guest surfaceflinger: EXITED"
fi
"$BB" chroot $R /system/bin/bootanimation > $W/anim.log 2>&1 &
AN=$!
fi

# 7. Guest zygote + system_server inside pivoted namespace with private namespace mounts.
PUT=
for d in mnt postinstall; do
    [ -d "$R/$d" ] && { PUT=$d; break; }
done
[ -n "$PUT" ] || die "no guest directory available for pivot_root"
{
    echo '#!/system/bin/sh'
    echo "/system/bin/umount -l /$PUT 2>/dev/null || /system/bin/toybox umount -l /$PUT 2>/dev/null"
    echo "if awk '\$5 ~ \"^/$PUT(/|\$)\"' /proc/self/mountinfo | grep -q .; then"
    echo "    echo 'FATAL: host mounts still under /$PUT'; exit 1"
    echo "fi"
    echo "/system/bin/mount -t tmpfs tmpfs /mnt 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /mnt 2>/dev/null"
    echo '/system/bin/mount --make-shared /mnt 2>/dev/null || /system/bin/toybox mount --make-shared /mnt 2>/dev/null || true'
    echo '/system/bin/mkdir -p /mnt/user/0 /mnt/installer /mnt/androidwritable'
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
    # Daemons init would start. Feature-flag storage must exist before zygote.
    echo '/system/bin/mkdir -p /metadata/aconfig/flags /metadata/aconfig/maps /metadata/aconfig/boot'
    echo '/system/bin/chmod -R 775 /metadata/aconfig'
    echo '/system/bin/timeout 30 /system/bin/aconfigd-system platform-init > /data/aconfigd.log 2>&1; echo "exit $?" >> /data/aconfigd.log'
    echo '/system/bin/chown -R 1000:1000 /metadata/aconfig/flags /metadata/aconfig/maps /metadata/aconfig/boot'
    echo '(/system/bin/installd > /data/installd.log 2>&1; echo "exit $?" >> /data/installd.log) &'
    echo '/system/bin/idmap2d > /data/idmap2d.log 2>&1 &'
    echo '(/apex/com.android.art/bin/artd > /data/artd.log 2>&1; echo "exit $?" >> /data/artd.log) &'
    echo '(/system/bin/storaged > /data/storaged.log 2>&1; echo "exit $?" >> /data/storaged.log) &'
    if [ "$MODE" = go ]; then
        echo '/data/zygote_exec &'
        echo 'echo $! > /data/zygote.pid'
    fi
    echo 'wait'
} > "$R/data/zygote_launch.sh"
chmod 755 "$R/data/zygote_launch.sh"
rm -f $R/data/zygote.pid $W/zygote_logcat.txt $W/system_logcat.txt
# Guest init never runs, so label zygote's sockets as it creates them.
if [ "$MODE" = go ]; then
    (
        i=0; zy=0; usap=0
        while [ $i -lt 1200 ]; do
            if [ "$zy" = 0 ] && [ -S "$R/dev/socket/zygote" ]; then
                chcon u:object_r:zygote_socket:s0 "$R/dev/socket/zygote" 2>/dev/null && zy=1
            fi
            if [ "$usap" = 0 ] && [ -S "$R/dev/socket/usap_pool_primary" ]; then
                chcon u:object_r:zygote_socket:s0 "$R/dev/socket/usap_pool_primary" 2>/dev/null && usap=1
            fi
            if [ "$zy" = 1 ] && [ "$usap" = 1 ]; then
                echo "$(date +%T) guest zygote sockets labeled zygote_socket"
                break
            fi
            sleep 0.05; i=$((i + 1))
        done
    ) &
fi
"$BB" unshare -m --propagation private "$BB" sh -c "cd '$R' || exit 1; '$BB' mount --make-rprivate /; if ! '$BB' pivot_root . '$PUT'; then '$BB' mount --bind . . && '$BB' pivot_root . '$PUT' || exit 1; fi; exec /system/bin/sh /data/zygote_launch.sh" > $W/zygote.log 2>&1 &
ZY=$!
daemon_logs() {
    echo "=== guest daemons ==="
    for f in aconfigd installd idmap2d artd storaged; do echo "-- $f"; tail -n 8 $R/data/$f.log 2>/dev/null; done
    echo "-- logcat"
    timeout 10 logcat -d -b main,system,crash -T "$since" 2>/dev/null | grep -iE "installd|aconfig|artd|storaged|CANNOT LINK|Fatal signal" | grep -vE "Installer|PackageManager|PlatformAconfig|FeatureFlags|not found; trying|Waited one second|MiStc" | tail -n 60
    echo "-- denials"
    dmesg | grep -E "avc:.*(installd|aconfig|artd|storaged)" | tail -n 10
}
if [ "$MODE" = daemons ]; then
    sleep 20
    for s in installd idmap artd storaged; do
        echo "$s service: $(timeout 3 service check $s 2>&1 | tail -n 1)"
    done
    daemon_logs
    echo "RESULT: daemons run done"
    exit 0
fi
i=0
while [ $i -lt 90 ] && kill -0 $ZY 2>/dev/null; do
    sleep 1; i=$((i + 1))
    for p in $(pidof system_server 2>/dev/null); do
        case " $host_ss " in *" $p "*) ;; *) SS=$p ;; esac
    done
    [ -n "$SS" ] && break
done
ZP=$(cat $R/data/zygote.pid 2>/dev/null)
echo "guest zygote: ${ZP:-no pid} (launcher pid $ZY)"
timeout 10 logcat -d --pid=${ZP:-$ZY} -T "$since" > $W/zygote_logcat.txt 2>/dev/null
if [ -z "$SS" ]; then
    SS=$(grep -o 'Forked child process [0-9][0-9]*' $W/zygote_logcat.txt | tail -n 1 | awk '{print $NF}')
fi
if [ -n "$SS" ]; then
    echo "guest system_server: forked (pid $SS)"
    if kill -0 $SS 2>/dev/null; then
        sleep 90
        if kill -0 $SS 2>/dev/null; then
            echo "guest system_server: running after 90s"
        else
            echo "guest system_server: exited"
        fi
    else
        echo "guest system_server: exited"
    fi
    timeout 10 logcat -d --pid=$SS -T "$since" > $W/system_logcat.txt 2>/dev/null
    timeout 10 logcat -d --pid=${ZP:-$ZY} -T "$since" > $W/zygote_logcat.txt 2>/dev/null
else
    echo "guest system_server: not forked"
fi
kill -0 $SF 2>/dev/null && echo "guest surfaceflinger (end): running" || echo "guest surfaceflinger (end): EXITED"
kill -0 $AN 2>/dev/null && echo "guest bootanimation (end): running" || echo "guest bootanimation (end): EXITED"

# Collect the guest's display log before HyperOS's SurfaceFlinger comes back.
timeout 10 logcat -d --pid=$SF -T "$since" 2>/dev/null | tail -n 60 > $W/sf_logcat.txt
timeout 10 logcat -d --pid=$AN -T "$since" 2>/dev/null | tail -n 20 >> $W/sf_logcat.txt

# 8. Back to HyperOS, then dump logs.
SSPID=$SS  # restore clears SS
restore
echo "=== bridge ==="; grep -E "HAL-only|apex|guest stub|sync:|REFUSED|fail|died" $W/bridge.log | tail -n 15
echo "=== properties ==="; tail -n 15 $W/propd.log
echo "=== zygote stderr ==="; tail -n 20 $R/data/zygote_stderr.log 2>/dev/null; tail -n 20 $W/zygote.log 2>/dev/null
echo "=== zygote tail ==="; tail -n 8 $W/zygote_logcat.txt 2>/dev/null
daemon_logs
echo "=== still waiting on ==="
grep -oE "Waited one second for [^ ]+|Waiting for service '[^']+'|[A-Za-z_]+ not found; trying again" $W/system_logcat.txt 2>/dev/null | sort | uniq -c
echo "=== boot stages reached ==="
grep -E "SystemServerTiming: Start|Starting phase" $W/system_logcat.txt 2>/dev/null | tail -n 20
echo "=== system_server main thread, last lines ==="
awk -v p="$SSPID" '$3==p && $4==p' $W/system_logcat.txt 2>/dev/null | tail -n 30 | cut -c1-400
echo "=== system_server logcat (repeats removed) ==="
grep -vE "lowmemorykiller|lmkd|Connection failed: java.io.IOException|Camera|storaged not found|Waited one second" $W/system_logcat.txt 2>/dev/null | tail -n 80 | cut -c1-400
echo "=== surfaceflinger logcat ==="
grep -v AdrenoVK $W/sf_logcat.txt 2>/dev/null | tail -n 12
[ -n "$SSPID" ] && { echo "=== denials for guest system_server ==="; dmesg | grep -E "avc:.*pid=$SSPID " | tail -n 20; }
