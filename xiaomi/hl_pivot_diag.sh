#!/system/bin/sh
# Diagnoses why Android 17 zygote sees APEX files as mount-relative paths
# (/javalib/core-oj.jar) after pivot_root, even though /system files resolve
# correctly. Reports /proc/self/fd and mountinfo at each stage.
# This is read-only against system.img and uses only private mount namespaces.
# Run: su -c sh /sdcard/Download/hl_pivot_diag.sh
OUT=/sdcard/Download/hl_pivot_diag.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
R=$W/rootfs
IMG=$W/system.img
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
    [ -f "$IMG" ] || { echo "Missing $IMG"; exit 1; }
    "$BB" unshare -m --propagation private "$BB" sh "$0" --inside > "$OUT" 2>&1
    echo "target: Xiaomi 15 ($device), HyperOS $hyper" >> "$OUT"
    echo "Saved: $OUT"
    exit 0
fi

die() { echo "DIAG FAIL: $1"; exit 1; }

cleanup() {
    umount -l $R/apex/testmod/loop 2>/dev/null
    umount -l $R/apex/testmod 2>/dev/null
    umount -l $R/apex 2>/dev/null
    umount -l $R 2>/dev/null
}
trap cleanup EXIT

mkdir -p $R $W/payload
mount -t ext4 -o ro,loop $IMG $R || die "ext4 mount failed"
mount -t tmpfs tmpfs $R/apex || die "tmpfs /apex failed"
mkdir -p $R/apex/testmod || die "mkdir testmod failed"
mount -t tmpfs tmpfs $R/apex/testmod || die "tmpfs testmod failed"
echo hello > $R/apex/testmod/f || die "write testmod f failed"
mkdir -p $R/apex/testmod/loop || die "mkdir loop failed"
mount -o ro,loop $IMG $R/apex/testmod/loop || die "nested loop mount failed"

cat > $R/apex/testmod/dump.sh <<'EOS'
#!/system/bin/sh
PATH=/system/bin:/apex/com.android.runtime/bin
label="$1"
echo "=== $label ==="
echo "root=$(readlink /proc/self/root) cwd=$(readlink /proc/self/cwd)"
for p in /system/build.prop /apex/testmod/f /apex/testmod/loop/system/build.prop; do
    if [ -r "$p" ]; then
        exec 9<"$p"
        echo "$p -> $(readlink /proc/$$/fd/9)"
        exec 9<&-
    else
        echo "$p: OPEN FAIL"
    fi
done
echo "selected mountinfo (id parent root mountpoint):"
grep -E ' / | /apex | /apex/testmod | /apex/testmod/loop | /mnt ' /proc/self/mountinfo
echo "selected mounts:"
grep -E ' / | /apex | /apex/testmod | /apex/testmod/loop | /mnt ' /proc/mounts
EOS
chmod 755 $R/apex/testmod/dump.sh

echo "=== outer namespace: open guest files by host path ==="
for p in $R/system/build.prop $R/apex/testmod/f $R/apex/testmod/loop/system/build.prop; do
    if exec 9<"$p"; then
        echo "$p -> $("$BB" readlink /proc/$$/fd/9)"
        exec 9<&-
    else
        echo "$p: OPEN FAIL"
    fi
done
grep -E ' / | /apex | /apex/testmod | /apex/testmod/loop ' /proc/self/mountinfo

echo
echo "########## STEP A: chroot to guest rootfs, then guest dump ##########"
"$BB" chroot $R /system/bin/sh /apex/testmod/dump.sh "chroot to E (no unshare, no pivot)"

echo
echo "########## STEP B: inner unshare, before/after pivot_root and umount ##########"
"$BB" unshare -m --propagation private "$BB" sh -c '
R="$1"; BB="$2"
cd "$R" || exit 1
echo "--- inner child before pivot_root ---"
echo "root=$("$BB" readlink /proc/self/root) cwd=$("$BB" readlink /proc/self/cwd)"
for p in "$R/system/build.prop" "$R/apex/testmod/f" "$R/apex/testmod/loop/system/build.prop"; do
    if exec 9<"$p"; then
        echo "$p -> $("$BB" readlink /proc/self/fd/9)"
        exec 9<&-
    else
        echo "$p: OPEN FAIL"
    fi
done
"$BB" grep -E " / | /apex | /apex/testmod | /apex/testmod/loop " /proc/self/mountinfo
"$BB" pivot_root "$R" "$R/mnt" || { echo "pivot_root FAILED: $?"; exit 1; }
echo "pivot_root returned success"
/system/bin/sh /apex/testmod/dump.sh "pivot_root done, BEFORE umount -l /mnt"
/system/bin/umount -l /mnt
echo "umount -l /mnt exit=$?"
/system/bin/sh /apex/testmod/dump.sh "AFTER umount -l /mnt"
' sh "$R" "$BB"

echo
echo "########## STEP C: pivot_root, then mount fresh apex on /apex ##########"
"$BB" unshare -m --propagation private "$BB" sh -c '
R="$1"; BB="$2"
"$BB" pivot_root "$R" "$R/mnt" || { echo "pivot_root FAILED: $?"; exit 1; }
PATH=/system/bin:/apex/com.android.runtime/bin; export PATH
echo "--- fresh mounts after pivot_root ---"
mount -t tmpfs tmpfs /apex || echo "mount tmpfs /apex failed"
mkdir -p /apex/fresh
mount -t tmpfs tmpfs /apex/fresh || echo "mount tmpfs /apex/fresh failed"
echo fresh > /apex/fresh/f
mkdir -p /apex/fresh/loop
mount -o ro,loop /mnt/data/local/tmp/hl_a17/system.img /apex/fresh/loop || echo "mount nested loop failed"
for p in /apex/fresh/f /apex/fresh/loop/system/build.prop /system/build.prop; do
    if exec 9<"$p"; then
        echo "$p -> $(readlink /proc/self/fd/9)"
        exec 9<&-
    else
        echo "$p: OPEN FAIL"
    fi
done
echo "mountinfo:"
grep -E " / | /apex | /apex/fresh | /mnt " /proc/self/mountinfo
/system/bin/umount -l /mnt
echo "umount -l /mnt exit=$?"
echo "--- after umount old root ---"
for p in /apex/fresh/f /apex/fresh/loop/system/build.prop /system/build.prop; do
    if exec 9<"$p"; then
        echo "$p -> $(readlink /proc/self/fd/9)"
        exec 9<&-
    else
        echo "$p: OPEN FAIL"
    fi
done
' sh "$R" "$BB"

echo
echo "DIAG DONE"
