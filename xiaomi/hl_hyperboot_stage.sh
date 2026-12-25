#!/system/bin/sh
# Stage the HyperBoot session helpers from /sdcard/Download into
# /data/local/tmp/hyperboot and run hb_switch.sh. Useful for testing the
# production scripts before installing the app.
#
#   su -c sh /sdcard/Download/hl_hyperboot_stage.sh dry
#   su -c sh /sdcard/Download/hl_hyperboot_stage.sh go
#   su -c sh /sdcard/Download/hl_hyperboot_stage.sh status
#   su -c sh /sdcard/Download/hl_hyperboot_stage.sh return
#
# Needs hb_env.sh, hb_switch.sh, hb_return.sh, hb_bridge, zygote_exec, propd
# and 7zz in /sdcard/Download. Output is saved to
# /sdcard/Download/hl_hyperboot_stage.txt.
W=/data/local/tmp/hyperboot
S=/sdcard/Download
OUT=/sdcard/Download/hl_hyperboot_stage.txt
[ "$(id -u)" = 0 ] || { echo "Run as root: su -c sh $0"; exit 1; }
case "$1" in
dry|go|status|return) ;;
*) echo "Usage: su -c sh $0 dry|go|status|return"; exit 1 ;;
esac
for f in hb_env.sh hb_switch.sh hb_return.sh hb_bridge zygote_exec propd 7zz; do
    [ -f "$S/$f" ] || { echo "Missing $S/$f"; exit 1; }
done
mkdir -p "$W" || exit 1
for f in hb_env.sh hb_switch.sh hb_return.sh hb_bridge zygote_exec propd 7zz; do
    cp -f "$S/$f" "$W/$f" || exit 1
done
chmod 755 "$W/hb_env.sh" "$W/hb_switch.sh" "$W/hb_return.sh" \
    "$W/hb_bridge" "$W/zygote_exec" "$W/propd" "$W/7zz"

# Adopt the image already extracted by the earlier test scripts if the
# production path has none yet (hard link when possible, no extra storage).
if [ ! -f "$W/system.img" ] && [ -f /data/local/tmp/hl_a17/system.img ]; then
    if ln /data/local/tmp/hl_a17/system.img "$W/system.img" 2>/dev/null || \
       cp -f /data/local/tmp/hl_a17/system.img "$W/system.img"; then
        chmod 644 "$W/system.img"
        chcon u:object_r:ksu_file:s0 "$W/system.img" 2>/dev/null || true
        echo "Adopted existing image: /data/local/tmp/hl_a17/system.img -> $W/system.img"
    fi
fi
[ -f "$W/system.img" ] || { echo "Missing $W/system.img (install a LineageOS image from the app first)"; exit 1; }

sh "$W/hb_switch.sh" "$@" > "$OUT" 2>&1
rc=$?
cat "$OUT"
echo "Saved: $OUT"
exit $rc
