#!/usr/bin/env bash
# Builds devapp into out/HyperBootDev.apk. Needs ANDROID_HOME and a JDK.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
BT="$ANDROID_HOME/build-tools/$(ls "$ANDROID_HOME/build-tools" | sort -V | tail -n 1)"
JAR="$ANDROID_HOME/platforms/android-34/android.jar"
B=build/devapp
KS=${KEYSTORE:-keystore/dev.keystore}
rm -rf "$B"
mkdir -p "$B/classes" "$B/dex" out "$(dirname -- "$KS")"
"$BT/aapt2" link -I "$JAR" --manifest devapp/AndroidManifest.xml -o "$B/base.apk"
javac -source 1.8 -target 1.8 -cp "$JAR" -d "$B/classes" devapp/src/com/hyperboot/dev/*.java
"$BT/d8" --lib "$JAR" --output "$B/dex" "$B"/classes/com/hyperboot/dev/*.class
(cd "$B/dex" && zip -q -u ../base.apk classes.dex)
"$BT/zipalign" -f -p 4 "$B/base.apk" "$B/aligned.apk"
[ -f "$KS" ] || keytool -genkey -keystore "$KS" -storepass android -keypass android \
    -alias dev -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=HyperBoot Dev"
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --ks-key-alias dev --out out/HyperBootDev.apk "$B/aligned.apk"
