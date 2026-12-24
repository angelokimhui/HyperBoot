#!/system/bin/sh
# Shows what path /proc/self/fd reports for an ART APEX jar under chroot, after
# pivot_root, and after the old root is unmounted. Private mount namespaces
# only; HyperOS keeps running. Uses the static KernelSU busybox inside the
# guest, so no guest binaries or runtime APEX are needed.
# Run: su -c sh /sdcard/Download/hl_pivot_diag.sh
OUT=/sdcard/Download/hl_pivot_diag.txt
BB=${BB:-/data/adb/ksu/bin/busybox}
W=${W:-/data/local/tmp/hl_a17}
R=$W/rootfs
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
case "$1" in
--inside) ;;
*)
    [ "$(getprop ro.product.device)" = dada ] || { echo "Refusing: Xiaomi 15 (dada) only"; exit 1; }
    [ -f $W/system.img ] || { echo "Missing $W/system.img"; exit 1; }
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    grep "^path" "$OUT"
    echo "Saved: $OUT"
    exit 0
    ;;
esac

die() { echo "DIAG FAIL: $1"; exit 1; }
trap 'umount -l $R 2>/dev/null; rm -f $W/art.img $W/art.apex' EXIT
mkdir -p $R
mount -t ext4 -o ro,loop $W/system.img $R || die "rootfs mount"
mount -t tmpfs tmpfs $R/apex || die "tmpfs /apex"
"$BB" unzip -p $R/system/apex/com.android.art.capex original_apex > $W/art.apex || die "unpack capex"
"$BB" unzip -p $W/art.apex apex_payload.img > $W/art.img || die "unpack payload"
chcon u:object_r:ksu_file:s0 $W/art.img 2>/dev/null
mkdir -p $R/apex/com.android.art
mount -o ro,loop $W/art.img $R/apex/com.android.art || die "art mount"
mount -t tmpfs tmpfs $R/data || die "tmpfs /data"
cp "$BB" $R/data/busybox && chmod 755 $R/data/busybox || die "copy busybox"
mount --bind /proc $R/proc || die "bind /proc"

cat > $R/data/dump.sh <<'EOS'
B=/data/busybox
echo "=== $1 ==="
for f in /system/build.prop /apex/com.android.art/javalib/core-oj.jar; do
    exec 9<"$f" || continue
    echo "path $1: $f -> $($B readlink /proc/$$/fd/9)"
    exec 9<&-
done
$B grep -E ' / | /apex| /mnt ' /proc/self/mountinfo
EOS

"$BB" chroot $R /data/busybox sh /data/dump.sh chroot
cd $R || die "cd rootfs"
"$BB" unshare -m --propagation private "$BB" sh -c '
"$1" pivot_root . mnt || { echo "DIAG FAIL: pivot_root"; exit 1; }
cd /
/data/busybox sh /data/dump.sh pivot-before-umount
/data/busybox umount -l /mnt || echo "DIAG FAIL: umount old root"
/data/busybox sh /data/dump.sh pivot-after-umount
' sh "$BB"
cd /
echo "DIAG DONE"
