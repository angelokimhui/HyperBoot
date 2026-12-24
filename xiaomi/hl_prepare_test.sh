#!/system/bin/sh
# Xiaomi 15 dry run: mounts the Android 17 GSI as a rootfs, binds vendor/odm and
# unpacks + mounts every guest APEX, all in a private mount namespace.
# No watchdog, panic, loop-node or SELinux-mode changes. No screen switch.
# Needs /data/local/tmp/hl_a17/system.img from hl_gsi_check.sh.
# Run: su -c sh /sdcard/Download/hl_prepare_test.sh
OUT=/sdcard/Download/hl_prepare_test.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
[ -f $W/system.img ] || { echo "Run hl_gsi_check.sh first"; exit 1; }
if [ "$1" != "--inside" ]; then
    echo "Testing (a few minutes)..."
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    grep -E "^(FAIL|RESULT)" "$OUT"
    echo "Saved: $OUT"
    exit 0
fi
R=$W/rootfs
A=$W/apex
P=$W/payload
fails=0
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
mkdir -p $R $A $P
chcon u:object_r:ksu_file:s0 $W/system.img
mount -t ext4 -o ro,loop $W/system.img $R || { echo "RESULT: rootfs mount failed"; exit 1; }
echo "=== bind vendor partitions ==="
for d in vendor odm vendor_dlkm; do
    [ -d /$d ] || continue
    if [ -d $R/$d ] && mount --bind /$d $R/$d; then echo "ok $d"; else fail "bind $d"; fi
done
for d in dev proc sys data apex linkerconfig mnt storage; do
    [ -d $R/$d ] || fail "rootfs has no /$d mount point"
done
echo "=== guest apex ==="
for f in $R/system/apex/* $R/system/system_ext/apex/*; do
    [ -f "$f" ] || continue
    n=$(basename "$f"); n=${n%.capex}; n=${n%.apex}
    img=$P/$n.img
    case "$f" in
        *.capex) "$BB" unzip -p "$f" original_apex > $P/$n.apex && "$BB" unzip -p $P/$n.apex apex_payload.img > $img; rm -f $P/$n.apex ;;
        *) "$BB" unzip -p "$f" apex_payload.img > $img ;;
    esac
    [ -s $img ] || { fail "$n: unpack"; continue; }
    chcon u:object_r:ksu_file:s0 $img
    mkdir -p $A/$n
    if mount -o ro,loop $img $A/$n 2>&1; then echo "ok $n"; else fail "$n: mount"; fi
done
echo "=== kernel messages ==="
dmesg | grep -E "avc:.*hl_a17|EXT4-fs.*error|erofs.*err" | tail -15
# Namespace exit drops every mount; unmount anyway so loops are released now.
for m in $A/*; do umount $m 2>/dev/null; done
umount $R/vendor $R/odm $R/vendor_dlkm 2>/dev/null
umount $R
rm -rf $P
rmdir $A/* $A $R 2>/dev/null
echo "RESULT: finished, $fails failure(s)"
