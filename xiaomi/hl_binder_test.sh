#!/system/bin/sh
# Tests whether a second, private binderfs can be mounted (needed for isolated mode).
# The mount lives in a private namespace and disappears when the script ends.
# Run: su -c sh /sdcard/Download/hl_binder_test.sh
OUT=/sdcard/Download/hl_binder_test.txt
BB=/data/adb/ksu/bin/busybox
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB" | tee "$OUT"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
"$BB" unshare -m --propagation private "$BB" sh -c '
D=/data/local/tmp/hl_bfs
mkdir -p $D
if mount -t binder binder $D; then
    echo "RESULT: PASS"; ls -l $D
    umount $D
else
    echo "RESULT: FAIL"; dmesg | tail -15
fi
rmdir $D
' > "$OUT" 2>&1
cat "$OUT"
