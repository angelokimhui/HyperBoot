#!/system/bin/sh
# Stage a LineageOS 24.0 device-tree build for Xiaomi 15 (dada) into
# /data/local/tmp/hyperboot instead of a single GSI system.img.
#
# Input: the flashable OTA zip from https://dl.ilovekt.com/lineage/dada/gapps/
# (e.g. lineage-24.0-20261230-UNOFFICIAL-GAPPS-dada.zip). Only the read-only
# system-side images are kept: system.img, system_ext.img and product.img.
# HyperOS's kernel, vendor, odm and radio stay untouched and in use. The ROM's
# three device overlays live in its vendor image, which is not used, so they
# are copied out of vendor.img into $W/overlays and applied to the guest's
# /product/overlay by hb_switch.sh.
#
#   su -c sh dada_rom_stage.sh /sdcard/Download/lineage-24.0-20261230-UNOFFICIAL-GAPPS-dada.zip
#
# Requires payload-dumper-go (static linux/arm64 build) at
# /data/local/tmp/dada-rom/payload-dumper-go. The HyperBoot scripts and
# helpers must already be staged in /data/local/tmp/hyperboot (the app, or
# hl_hyperboot_stage.sh).
ZIP=${1:?usage: dada_rom_stage.sh <lineage-*-dada.zip> [payload-dumper-go]}
DUMPER=${2:-/data/local/tmp/dada-rom/payload-dumper-go}
W=/data/local/tmp/hyperboot
TMP=/data/local/tmp/dada-rom/extract
BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=/data/adb/ap/bin/busybox
[ -x "$BB" ] || BB=/data/adb/magisk/busybox
[ -x "$BB" ] || BB=/system/bin/busybox
[ -x "$BB" ] || { echo "Missing busybox"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0 <zip>"; exit 1; }
[ "$(getprop ro.product.device)" = dada ] || { echo "Refusing: not a Xiaomi 15 (dada)"; exit 1; }
[ -f "$ZIP" ] || { echo "Missing zip: $ZIP"; exit 1; }
[ -x "$DUMPER" ] || { echo "Missing payload-dumper-go: $DUMPER"; exit 1; }
[ -f "$W/hb_switch.sh" ] || { echo "HyperBoot is not staged in $W"; exit 1; }
if [ -f "$W/session_active" ]; then
    echo "A HyperBoot session is active. Return to HyperOS first."
    exit 1
fi

rm -rf "$TMP" && mkdir -p "$TMP" || exit 1
echo "extracting system, system_ext, product, vendor from $ZIP"
"$DUMPER" -p system,system_ext,product,vendor -o "$TMP" "$ZIP" || {
    echo "payload-dumper-go failed"
    exit 1
}
for img in system system_ext product; do
    [ -f "$TMP/$img.img" ] || { echo "Missing $img.img in payload"; exit 1; }
done

# Overlays from the ROM's /vendor/overlay (vendor: true in the device tree).
# They include the Xiaomi 15 overlays and the common framework/Settings/SystemUI/
# Nfc/SecureElement/Tethering/Wifi overlays. All of them are needed by the guest
# because stock vendor keeps HyperOS's own overlays, which hb_switch.sh masks.
mkdir -p "$W/overlays"
rm -f "$W/overlays"/*.apk
if [ -f "$TMP/vendor.img" ]; then
    VM="$TMP/vendor_mnt"
    mkdir -p "$VM"
    chcon u:object_r:ksu_file:s0 "$TMP/vendor.img" 2>/dev/null || true
    if "$BB" mount -t erofs -o ro,loop "$TMP/vendor.img" "$VM" 2>/dev/null ||
       "$BB" mount -t ext4 -o ro,loop "$TMP/vendor.img" "$VM" 2>/dev/null; then
        for apk in "$VM"/overlay/*.apk; do
            [ -f "$apk" ] && cp -f "$apk" "$W/overlays/"
        done
        "$BB" umount "$VM"
        echo "ROM vendor overlays: $(ls "$W/overlays"/*.apk 2>/dev/null | wc -l)"
    else
        echo "warning: could not mount vendor.img for vendor overlays"
    fi
fi

for img in system system_ext product; do
    rm -f "$W/$img.img"
    mv -f "$TMP/$img.img" "$W/$img.img" || exit 1
    chmod 644 "$W/$img.img"
    chcon u:object_r:ksu_file:s0 "$W/$img.img" 2>/dev/null || true
done
rm -rf "$TMP" "$W/guestdata"
echo "installed:"
ls -lh "$W/system.img" "$W/system_ext.img" "$W/product.img" "$W/overlays"/*.apk 2>/dev/null
