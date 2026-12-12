#!/usr/bin/env bash
# Build the test-only driver for debug-signed emulator installations.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$src/../../.." && pwd)
wire="$root/apps/client_flutter/android/app/src/main/java/com/example/securemesh_client"
out=$(mktemp -d)
cd "$out"
sdk=${ANDROID_HOME:?set ANDROID_HOME}
tools="$sdk/build-tools/36.0.0"
platform="$sdk/platforms/android-35/android.jar"
mkdir classes
javac --release 11 -classpath "$platform" -d classes "$src/NearbyWireInstrumentation.java" "$wire/NearbyGattWire.java" "$wire/NearbySealedFrames.java"
jar cf runner.jar -C classes .
"$tools/d8" --min-api 31 --lib "$platform" runner.jar
"$tools/aapt2" link -I "$platform" --manifest "$src/AndroidManifest.xml" -o app.apk
zip -q app.apk classes.dex
"$tools/zipalign" -f 4 app.apk aligned.apk
"$tools/apksigner" sign --ks "$HOME/.android/debug.keystore" --ks-key-alias androiddebugkey \
    --ks-pass pass:android --key-pass pass:android --out test.apk aligned.apk
echo "$out/test.apk"
