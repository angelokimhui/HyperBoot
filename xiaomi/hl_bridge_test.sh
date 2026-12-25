#!/system/bin/sh
# Bridge test while HyperOS keeps running: private binderfs + second
# servicemanager + hb_bridge, all inside a private mount namespace.
# Needs hb_bridge next to this script.
# Run: su -c sh /sdcard/Download/hl_bridge_test.sh
OUT=/sdcard/Download/hl_bridge_test.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
SRC=/sdcard/Download/hb_bridge
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
if [ "$1" != "--inside" ]; then
    MODE=${1:-normal}
    [ -f $SRC ] || { echo "Put hb_bridge in Download first"; exit 1; }
    if [ "$MODE" = hal ]; then
        grep -qa '(netd stub)' $SRC && grep -qa '(dnsresolver stub)' $SRC && grep -qa '(audio stub)' $SRC || { echo "Old hb_bridge: download the newest one"; exit 1; }
    fi
    mkdir -p $W && cp $SRC $W/hb_bridge && chmod 755 $W/hb_bridge || exit 1
    echo "Testing $MODE (under a minute)..."
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside "$MODE" > "$OUT" 2>&1
    grep -E "^(RESULT|private|netd|dnsresolver|audio_policy|audio_flinger)" "$OUT"
    echo "Saved: $OUT"
    exit 0
fi
MODE=$2
HAL=
[ "$MODE" = hal ] && HAL=-hal
P=$W/binderfs
BR= SM=
cleanup() {
    [ -n "$BR" ] && kill $BR 2>/dev/null
    [ -n "$SM" ] && kill $SM 2>/dev/null
    sleep 1
    for d in binder hwbinder vndbinder; do umount -l /dev/binderfs/$d 2>/dev/null; done
    umount -l $P 2>/dev/null
    rm -f $W/bridge_ready
}
trap cleanup EXIT INT TERM
mkdir -p $P
rm -f $W/bridge_ready
mount -t binder binder $P || { echo "RESULT: binderfs failed"; exit 1; }
chmod 666 $P/binder $P/hwbinder $P/vndbinder
$W/hb_bridge /dev/binderfs/binder $P/binder $W/bridge_ready -v $HAL > $W/bridge.log 2>&1 &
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
echo "private registry: $(timeout 10 service list 2>&1 | head -n 1)"
for s in android.hardware.graphics.composer3.IComposer/default android.hardware.graphics.allocator.IAllocator/default \
    android.hardware.security.keymint.IKeyMintDevice/default android.hardware.security.keymint.IKeyMintDevice/strongbox \
    android.hardware.gatekeeper.IGatekeeper/default android.hardware.weaver.IWeaver/default \
    android.system.keystore2.IKeystoreService/default vold lock_settings; do
    echo "$s: $(timeout 5 service check $s 2>&1 | tail -n 1)"
done
if [ -n "$HAL" ]; then
    echo "netd: $(timeout 5 service check netd 2>&1 | tail -n 1)"
    echo "=== netd stub call (no error, zeros) ==="
    timeout 5 service call netd 1 2>&1 | head -n 2
    echo "dnsresolver: $(timeout 5 service check dnsresolver 2>&1 | tail -n 1)"
    echo "=== dnsresolver stub call (no error, zeros) ==="
    timeout 5 service call dnsresolver 1 2>&1 | head -n 2
    echo "audio_policy: $(timeout 5 service check media.audio_policy 2>&1 | tail -n 1)"
    echo "=== audio_policy stub call (no error, zeros) ==="
    timeout 5 service call media.audio_policy 1 2>&1 | head -n 2
    echo "audio_flinger: $(timeout 5 service check media.audio_flinger 2>&1 | tail -n 1)"
    echo "=== audio_flinger stub call (no error, zeros) ==="
    timeout 5 service call media.audio_flinger 1 2>&1 | head -n 2
    echo "=== suspend_control_internal enable (true) ==="
    timeout 5 service call suspend_control_internal 1 2>&1 | head -n 2
    echo "=== suspend_control_internal getWakeLockStats (empty) ==="
    timeout 5 service call suspend_control_internal 3 2>&1 | head -2
fi
echo "=== dumpsys battery via bridge ==="
timeout 10 dumpsys battery 2>&1 | head -n 6
echo "=== weaver stub call (must fail, not hang) ==="
timeout 5 service call android.hardware.weaver.IWeaver/default 1 2>&1 | head -n 2
echo "=== bridge log ==="
grep -vE "host->guest [^ ]+ \(stability" $W/bridge.log | head -n 80
echo "=== servicemanager log ==="; tail -n 15 $W/sm.log
echo "=== denials ==="; dmesg | grep -E "avc:.*(servicemanager|hb_bridge|binder)" | tail -n 15
echo "RESULT: bridge ready=$ready"
