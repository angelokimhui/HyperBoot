#!/system/bin/sh
# Starts the Android 17 zygote inside the GSI with its own sockets and lets it
# fork the first system_server, while HyperOS keeps running. No screen switch.
# Needs ol_bridge, zygote_exec and propd in Download and system.img from hl_gsi_check.sh.
# Run: su -c sh /sdcard/Download/hl_system_test.sh
OUT=/sdcard/Download/hl_system_test.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
SRC=/sdcard/Download/ol_bridge
ZSRC=/sdcard/Download/zygote_exec
PSRC=/sdcard/Download/propd
R=$W/rootfs
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
if [ "$1" != "--inside" ]; then
    device=$(getprop ro.product.device 2>/dev/null)
    hyper=$(getprop ro.mi.os.version.name 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.miui.ui.version.name 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.mi.os.version.code 2>/dev/null)
    [ -n "$hyper" ] || hyper=$(getprop ro.mi.os.version.incremental 2>/dev/null)
    [ "$device" = dada ] && [ -n "$hyper" ] || {
        echo "Refusing: this test targets Xiaomi 15 (dada) running HyperOS; found device '$device', HyperOS '$hyper'."
        exit 1
    }
    [ -f $SRC ] && [ -f $ZSRC ] && [ -f $PSRC ] && [ -f $W/system.img ] || { echo "Need ol_bridge, zygote_exec and propd in Download and $W/system.img"; exit 1; }
    for m in REFUSED android.hardware.biometrics. HAL-only IApexService; do
        grep -qa "$m" $SRC || { echo "Old ol_bridge: download the newest one"; exit 1; }
    done
    cp $SRC $W/ol_bridge && chmod 755 $W/ol_bridge || exit 1
    cp $ZSRC $W/zygote_exec && chmod 755 $W/zygote_exec || exit 1
    cp $PSRC $W/propd && chmod 755 $W/propd || exit 1
    host_ss_before=$(pidof system_server 2>/dev/null)
    echo "Target: Xiaomi 15 (dada), HyperOS $hyper. Testing (a few minutes)..."
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    host_ss_after=$(pidof system_server 2>/dev/null)
    {
        echo "target: Xiaomi 15 ($device), HyperOS $hyper"
        if [ -n "$host_ss_after" ] && [ "$host_ss_before" = "$host_ss_after" ]; then
            echo "HyperOS system_server: still running (pid $host_ss_after)"
        else
            echo "HyperOS system_server: CHANGED ($host_ss_before -> $host_ss_after)"
        fi
    } >> "$OUT"
    grep -E "^(RESULT|guest|FAIL|HyperOS)" "$OUT"
    echo "Saved: $OUT"
    exit 0
fi
P=$W/binderfs
BR= SM= ZY= SS= KS= GK= CS= PD=
killtree() {
    for c in $(cat /proc/$1/task/$1/children 2>/dev/null); do killtree $c; done
    kill -9 $1 2>/dev/null
}
cleanup() {
    [ -n "$ZY" ] && killtree $ZY
    [ -n "$SS" ] && kill -9 $SS 2>/dev/null
    for p in $CS $GK $KS $PD $SM $BR; do kill -9 $p 2>/dev/null; done
    sleep 1
    umount -l $R 2>/dev/null
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    umount -l $W/host_binder 2>/dev/null; rm -f $W/host_binder
    rm -rf $W/bridge_ready $W/payload $W/capex $W/apex.list $W/zygote_exec $W/propd
}
trap cleanup EXIT
trap 'exit 1' INT TERM
die() { echo "RESULT: $1"; exit 1; }
echo "script: xiaomi/hl_system_test.sh (namespace keeper + zygote pid file + /mnt/user + propd with SELinux labels + HAL-only bridge + apexservice)"

# Private binder registry, so the guest never talks to HyperOS's directly.
mkdir -p $P
rm -f $W/bridge_ready
mount -t binder binder $P || die "binderfs failed"
chmod 666 $P/binder $P/hwbinder $P/vndbinder
touch $W/host_binder && mount --bind /dev/binderfs/binder $W/host_binder || die "cannot keep host binder"
for d in binder hwbinder vndbinder; do mount --bind $P/$d /dev/binderfs/$d || die "bind $d failed"; done
/system/bin/servicemanager > $W/sm.log 2>&1 &
SM=$!
# Guest rootfs
mkdir -p $R $W/payload
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || die "rootfs mount failed"
mount -t tmpfs tmpfs $R/apex
rm -rf $W/apex.list $W/capex; mkdir -p $W/capex
# Mount each APEX under the module name in its manifest, not its file name:
# the classpaths refer to /apex/<module name>.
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
    # versionCode is the manifest's second protobuf field (a varint).
    ver=$("$BB" unzip -p "$f" apex_manifest.pb | "$BB" od -An -v -tu1 | tr -s ' \n' '\n' | "$BB" awk 'NF{b[++c]=$1} END{i=3+b[2]; v=0; m=1; if(b[i]==16){do{i++; v+=(b[i]%128)*m; m*=128}while(b[i]>=128)} printf "%.0f", v}')
    echo "$n|$path|${ver:-0}|$pre" >> $W/apex.list
    chcon u:object_r:ksu_file:s0 $img
    mkdir -p $R/apex/$n
    mount -o ro,loop $img $R/apex/$n || echo "FAIL: apex $n"
done

# Bridge last: its apexservice stand-in needs the list built above.
$W/ol_bridge $W/host_binder $P/binder $W/bridge_ready -hal -apex=$W/apex.list > $W/bridge.log 2>&1 &
BR=$!
sleep 0.5
i=0
while [ ! -f $W/bridge_ready ] && kill -0 $BR 2>/dev/null && [ $i -lt 90 ]; do sleep 0.5; i=$((i + 1)); done
[ -f $W/bridge_ready ] || die "bridge not ready"

# Fresh guest /data skeleton: system_server runs as system (uid 1000) and
# expects the usual directories to exist before it starts.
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
    $R/data/anr $R/data/app $R/data/data $R/data/local/tmp \
    $R/data/media/0/Android $R/data/media/0/Download \
    $R/data/misc/surfaceflinger \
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

mount --rbind /dev $R/dev
# Hide HyperOS sockets (including property_service) from the guest; keep logging.
mount -t tmpfs tmpfs $R/dev/socket
touch $R/dev/socket/logdw && mount --bind /dev/socket/logdw $R/dev/socket/logdw
mount --bind /proc $R/proc
# Keep guest watchdog from triggering host kernel sysrq-c.
mount --bind /dev/null $R/proc/sysrq-trigger 2>/dev/null || die "could not hide /proc/sysrq-trigger"
mount --bind /sys $R/sys
mount --rbind /linkerconfig $R/linkerconfig
for d in vendor odm vendor_dlkm; do [ -d /$d ] && mount --bind /$d $R/$d; done

# The guest's own property area and property_service. Everything started below
# reads and writes these, never HyperOS's.
$W/propd $R > $W/propd.log 2>&1 &
PD=$!
i=0
while [ ! -S $R/dev/socket/property_service ] && kill -0 $PD 2>/dev/null && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
[ -S $R/dev/socket/property_service ] || { cat $W/propd.log; die "property service not ready"; }
grep "properties (" $W/propd.log

export ANDROID_ROOT=/system ANDROID_DATA=/data ANDROID_STORAGE=/storage
export ANDROID_ART_ROOT=/apex/com.android.art ANDROID_I18N_ROOT=/apex/com.android.i18n
export ANDROID_TZDATA_ROOT=/apex/com.android.tzdata

# The shell has HyperOS's classpaths. Replace them with the guest's own.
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
# Lines are "export NAME value" (init's syntax, not shell syntax).
while read -r cmd name value; do
    [ "$cmd" = export ] && export "$name=$value"
done < $R/data/classpath
[ -n "$BOOTCLASSPATH" ] || die "empty BOOTCLASSPATH"
echo "guest boot jars: $(echo "$BOOTCLASSPATH" | tr ':' '\n' | wc -l)"
for j in $(echo "$BOOTCLASSPATH" | tr ':' ' '); do [ -f "$R$j" ] || echo "FAIL: missing $j"; done

# Guest security daemons, started as in hl_security_test.sh.
"$BB" chroot $R /system/bin/keystore2 /data/misc/keystore > $W/keystore2.log 2>&1 &
KS=$!
sleep 3
"$BB" chroot $R /system/bin/gatekeeperd /data/misc/gatekeeper > $W/gatekeeperd.log 2>&1 &
GK=$!
if [ -x $R/system/bin/credstore ]; then
    "$BB" chroot $R /system/bin/credstore /data/misc/credstore > $W/credstore.log 2>&1 &
    CS=$!
fi
sleep 2
for x in keystore2:$KS gatekeeperd:$GK credstore:$CS; do
    p=${x#*:}
    [ -n "$p" ] || continue
    if kill -0 $p 2>/dev/null; then echo "guest ${x%:*}: running"; else echo "guest ${x%:*}: EXITED"; fi
done

rm -f $W/zygote_logcat.txt $W/system_logcat.txt
host_ss=$(pidof system_server 2>/dev/null)
since=$(date "+%m-%d %H:%M:%S.000")
# Run zygote in a child mount namespace whose root is the guest rootfs. With
# plain chroot, /proc/self/fd still reports /data/local/tmp/hl_a17/rootfs/apex/...,
# which Android 17's Zygote fd allowlist rejects at forkSystemServer. pivot_root
# changes the namespace root too, so the same files appear as /apex/... and
# /system/framework/... . The old host root is moved onto an existing guest
# directory and lazily unmounted before zygote starts.
#
# Zygote opens the boot jars during preload, then nativeInitNativeState calls
# unshare(CLONE_NEWNS) before forking. If this namespace has only zygote as a
# member, that unshare frees the namespace and detaches its mounts, so the
# already-open APEX fds resolve relative to their own mount (/javalib/...).
# Keep the launcher shell waiting in the namespace while zygote runs.
# system_server's child specialization needs a writable /mnt/user/0
# (MountEmulatedStorage), so provide a fresh tmpfs /mnt after unmounting the
# old host root.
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
    echo "# Rebuild guest /mnt views with shared/rslave propagation like init does."
    echo "/system/bin/mount -t tmpfs tmpfs /mnt 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /mnt 2>/dev/null"
    echo '/system/bin/mount --make-shared /mnt 2>/dev/null || /system/bin/toybox mount --make-shared /mnt 2>/dev/null || true'
    echo '/system/bin/mkdir -p /mnt/user/0 /mnt/installer /mnt/androidwritable'
    echo 'for v in installer androidwritable; do'
    echo '    /system/bin/mount --rbind /mnt/user /mnt/$v 2>/dev/null || /system/bin/toybox mount --rbind /mnt/user /mnt/$v 2>/dev/null || true'
    echo '    /system/bin/mount --make-rslave /mnt/$v 2>/dev/null || /system/bin/toybox mount --make-rslave /mnt/$v 2>/dev/null || true'
    echo 'done'
    echo "# Set up /data_mirror and /data/data binds for zygote isolation."
    echo '/system/bin/mount --bind /data/user/0 /data/data 2>/dev/null || /system/bin/toybox mount --bind /data/user/0 /data/data 2>/dev/null || true'
    echo '/system/bin/mount -t tmpfs tmpfs /data_mirror 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /data_mirror 2>/dev/null || true'
    echo '/system/bin/mkdir -p /data_mirror/data_de/null/0 /data_mirror/data_ce/null/0 /data_mirror/cur_profiles /data_mirror/ref_profiles'
    echo '/system/bin/chmod -R 777 /data_mirror 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/user_de/0 /data_mirror/data_de/null/0 2>/dev/null || /system/bin/toybox mount --bind /data/user_de/0 /data_mirror/data_de/null/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/user/0 /data_mirror/data_ce/null/0 2>/dev/null || /system/bin/toybox mount --bind /data/user/0 /data_mirror/data_ce/null/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/misc/profiles/cur /data_mirror/cur_profiles 2>/dev/null || /system/bin/toybox mount --bind /data/misc/profiles/cur /data_mirror/cur_profiles 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/misc/profiles/ref /data_mirror/ref_profiles 2>/dev/null || /system/bin/toybox mount --bind /data/misc/profiles/ref /data_mirror/ref_profiles 2>/dev/null || true'
    echo "# Guest emulated storage views."
    echo '/system/bin/mount -t tmpfs tmpfs /storage 2>/dev/null || /system/bin/toybox mount -t tmpfs tmpfs /storage 2>/dev/null || true'
    echo '/system/bin/mkdir -p /storage/emulated/0 /mnt/user/0/emulated'
    echo '/system/bin/mount --bind /data/media/0 /storage/emulated/0 2>/dev/null || /system/bin/toybox mount --bind /data/media/0 /storage/emulated/0 2>/dev/null || true'
    echo '/system/bin/mount --bind /data/media/0 /mnt/user/0/emulated 2>/dev/null || /system/bin/toybox mount --bind /data/media/0 /mnt/user/0/emulated 2>/dev/null || true'
    echo '/data/zygote_exec &'
    echo 'echo $! > /data/zygote.pid'
    echo 'wait'
} > "$R/data/zygote_launch.sh"
chmod 755 "$R/data/zygote_launch.sh"
rm -f $R/data/zygote.pid
"$BB" unshare -m --propagation private "$BB" sh -c "cd '$R' || exit 1; '$BB' mount --make-rprivate /; if ! '$BB' pivot_root . '$PUT'; then '$BB' mount --bind . . && '$BB' pivot_root . '$PUT' || exit 1; fi; exec /system/bin/sh /data/zygote_launch.sh" > $W/zygote.log 2>&1 &
ZY=$!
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
if kill -0 $ZY 2>/dev/null; then echo "guest zygote: running after ${i}s"; else echo "guest zygote: exited after ${i}s"; fi
timeout 15 logcat -d --pid=${ZP:-$ZY} -T "$since" > $W/zygote_logcat.txt 2>/dev/null
if [ -z "$SS" ]; then
    SS=$(grep -o 'Forked child process [0-9][0-9]*' $W/zygote_logcat.txt | tail -n 1 | awk '{print $NF}')
fi
if [ -n "$SS" ]; then
    echo "guest system_server: forked (pid $SS)"
    if kill -0 $SS 2>/dev/null; then
        sleep 30
        if kill -0 $SS 2>/dev/null; then echo "guest system_server: running after 30s"; else echo "guest system_server: exited"; fi
        timeout 15 logcat -d --pid=${ZP:-$ZY} -T "$since" > $W/zygote_logcat.txt 2>/dev/null
    else
        echo "guest system_server: exited"
    fi
    timeout 15 logcat -d --pid=$SS -T "$since" > $W/system_logcat.txt 2>/dev/null
else
    echo "guest system_server: not forked"
fi
echo "=== zygote stderr ==="; tail -n 30 $R/data/zygote_stderr.log 2>/dev/null; tail -n 20 $W/zygote.log 2>/dev/null
echo "=== zygote logcat ==="; tail -n 120 $W/zygote_logcat.txt
if [ ! -s $W/zygote_logcat.txt ]; then
    timeout 15 logcat -d -T "$since" > $W/all_logcat.txt 2>/dev/null
    echo "=== recent logcat fallback (zygote/crash) ==="
    grep -E "zygote|Zygote|app_process|libc +:|DEBUG|FATAL|Fatal|Abort|allowlist|AndroidRuntime" $W/all_logcat.txt | tail -n 160
fi
if [ -f $W/zygote_logcat.txt ]; then
    echo "=== zygote crash lines ==="
    grep -E "Abort message|Check failed|Not allowlisted|Socket name|Unable to fetch|System server process|Failed to reach|FATAL|Fatal signal|F zygote64" $W/zygote_logcat.txt | head -n 80
fi
echo "=== system_server logcat ==="; tail -n 150 $W/system_logcat.txt 2>/dev/null
if [ -n "$SS" ] && [ ! -s $W/system_logcat.txt ]; then
    timeout 15 logcat -d -T "$since" > $W/all_logcat.txt 2>/dev/null
    echo "=== system_server logcat fallback (pid $SS) ==="
    awk -v p="$SS" '$3==p' $W/all_logcat.txt | tail -n 150
fi
echo "=== denials (may include HyperOS) ==="; dmesg | grep -E "avc:.*(app_process|zygote|hl_a17)|app_process.*(segfault|killed)|zygote.*(segfault|killed)" | tail -n 20
[ -n "$SS" ] && { echo "=== denials for guest system_server ==="; dmesg | grep -E "avc:.*pid=$SS " | tail -n 20; }
echo "=== bridge ==="; grep -E "HAL-only|apex|sync:|REFUSED|fail|died" $W/bridge.log | tail -n 10
echo "=== properties ==="; tail -n 20 $W/propd.log
if [ -n "$SS" ] && kill -0 $SS 2>/dev/null; then
    echo "RESULT: system_server running"
elif kill -0 $ZY 2>/dev/null; then
    echo "RESULT: zygote running, system_server not running"
else
    echo "RESULT: zygote did not stay up"
fi
