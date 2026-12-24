#!/system/bin/sh
# Read-only HyperLineage/OneLineage feasibility probe. Changes nothing.
# Run: su -c sh /sdcard/Download/hl_probe.sh
OUT=/sdcard/Download/hl_probe.txt
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
sec() { echo; echo "=== $1 ==="; }
{
sec device
for p in ro.product.device ro.product.model ro.build.version.release ro.build.version.sdk \
    ro.build.version.incremental ro.vendor.api_level ro.board.platform ro.treble.enabled \
    ro.vndk.version ro.boot.verifiedbootstate ro.crypto.state ro.sf.lcd_density; do
    echo "$p=$(getprop $p)"
done
sec kernel; uname -r
sec root; id; getenforce; su -v 2>&1
sec binder; grep binder /proc/filesystems; grep binder /proc/mounts; ls /dev/binderfs
zcat /proc/config.gz 2>/dev/null | grep -E 'BINDER|OVERLAY_FS|_NS=|VETH|BLK_DEV_LOOP|EROFS'
sec filesystems; grep -E 'overlay|erofs|ext4' /proc/filesystems
sec storage; df -h /data; grep ' /data ' /proc/mounts
sec memory; grep -E 'MemTotal|SwapTotal' /proc/meminfo
sec security_hals; getprop | grep -E 'init\.svc\..*(weaver|gatekeeper|keymint|authsecret|strongbox)'
sec services; service list 2>/dev/null | grep -iE 'weaver|gatekeeper|keymint|ims|radio|wifi|composer|allocator|audio|camera|miui|xiaomi|qti'
sec hal_processes; ps -A -o NAME | grep -iE 'hal|vendor\.|ims|surfaceflinger|audioserver|cameraserver' | sort -u
sec apex; ls /system/apex /system_ext/apex
sec framework; ls /system/framework/*.jar /system_ext/framework/*.jar
sec ims_apps; pm list packages -f 2>/dev/null | grep -iE 'ims|permissioncontroller'
sec network; ls /sys/class/net
sec touch_display; ls /sys/class/touch /sys/class/backlight /sys/class/mi_display 2>&1
} > "$OUT" 2>&1
echo "Saved: $OUT"
