#!/system/bin/sh
# Ask an active HyperBoot session to hand the screen back to HyperOS.
# Safe to run when no session is active.
W=/data/local/tmp/hyperboot
if [ -f "$W/hb_env.sh" ] && [ -f "$W/hb_switch.sh" ]; then
    exec /system/bin/sh "$W/hb_switch.sh" return "$@"
fi
echo "HyperBoot is not staged in $W (open the HyperBoot app once)."
exit 1
