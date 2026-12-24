#!/system/bin/sh
# Unpacks a LineageOS 24 GSI and inspects it through a read-only mount in a
# private namespace. Nothing is switched or patched.
# Run: su -c sh /sdcard/Download/hl_gsi_check.sh [image.img|image.img.xz]
OUT=/sdcard/Download/hl_gsi_check.txt
BB=/data/adb/ksu/bin/busybox
W=/data/local/tmp/hl_a17
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
[ -x "$BB" ] || { echo "Missing $BB"; exit 1; }
{ [ "$(getprop ro.product.device 2>/dev/null)" = dada ] && [ -n "$(getprop ro.mi.os.version.name 2>/dev/null)$(getprop ro.miui.ui.version.name 2>/dev/null)$(getprop ro.mi.os.version.code 2>/dev/null)" ]; } || { echo "Refusing: this test is for Xiaomi 15 (dada) running HyperOS only"; exit 1; }
SRC=$1
[ -n "$SRC" ] || SRC=$(ls -t /sdcard/Download/lineage-24*EXT4*.img* 2>/dev/null | head -1)
[ -f "$SRC" ] || { echo "No image found. Pass the file path as an argument."; exit 1; }
mkdir -p $W/mnt
if [ -f $W/system.img ]; then
    echo "Using already unpacked $W/system.img"
else
    echo "Unpacking (can take a few minutes)..."
    case "$SRC" in
        *.xz) "$BB" xzcat "$SRC" > $W/system.img || { echo "Unpack failed"; rm -f $W/system.img; exit 1; } ;;
        *) cp "$SRC" $W/system.img || { echo "Copy failed"; rm -f $W/system.img; exit 1; } ;;
    esac
fi
{
echo "source=$SRC"
"$BB" sha256sum "$SRC"
ls -l $W/system.img
"$BB" unshare -m --propagation private "$BB" sh -c '
M=/data/local/tmp/hl_a17/mnt
I=/data/local/tmp/hl_a17/system.img
echo "label: $(ls -Z $I)"
echo "magic (expect 53 ef): $(od -An -tx1 -j1080 -N2 $I)"
if ! mount -t ext4 -o ro,loop $I $M; then
    echo "first mount failed:"; dmesg | grep -E "avc:.*(kernel|hl_a17|system.img|loop)" | tail -5
    echo "relabeling the image copy and retrying"
    chcon u:object_r:ksu_file:s0 $I; ls -Z $I
    if ! mount -t ext4 -o ro,loop $I $M; then
        echo "RESULT: MOUNT FAILED"; dmesg | grep -E "avc:|loop|EXT4" | tail -15; exit 1
    fi
fi
S=$M/system
[ -d $S ] || S=$M
echo "=== build ==="
grep -E "^ro\.(system\.build\.version\.(release|sdk)|build\.version\.(release|sdk|security_patch)|lineage\.version|build\.type|system\.product\.cpu\.abilist)=" $S/build.prop
echo "=== security binaries ==="
find $M -name "*keymint*" -o -name "*gatekeeper*" -o -name "keystore2*" -o -name "*weaver*" | sed "s|$M||"
echo "=== core binaries ==="
ls $S/bin | grep -E "servicemanager|zygote|app_process|surfaceflinger|installd|vold|apexd|init"
echo "=== apex ==="; ls $S/apex $S/system_ext/apex
echo "=== selinux ==="; ls $S/etc/selinux $S/etc/selinux/mapping
echo "=== framework ==="; ls -l $S/framework/framework.jar $S/framework/services.jar
echo "RESULT: OK"
umount $M
'
} > "$OUT" 2>&1
grep RESULT "$OUT"
echo "Saved: $OUT (unpacked image kept in $W)"
