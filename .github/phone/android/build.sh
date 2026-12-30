#!/usr/bin/env bash
# A single resource-free activity. Use the SDK on the hosted VM, no Gradle project.
set -euo pipefail
[[ $RUNNER_ENVIRONMENT == github-hosted && $ANDROID_SERIAL == emulator-5554 ]]
src=$(realpath "$(dirname "$0")")
work=$(mktemp -d "$RUNNER_TEMP/webview.XXXXXX")
cd "$work"
sdk="$ANDROID_HOME/platforms/android-35/android.jar"
export PATH="$ANDROID_HOME/build-tools/35.0.0:$PATH"
mkdir classes
javac --release 11 -cp "$sdk" -d classes "$src/MainActivity.java"
d8 --lib "$sdk" --min-api 33 --output . classes/test/moondng/phone/*.class
aapt2 link -I "$sdk" --manifest "$src/AndroidManifest.xml" --min-sdk-version 33 --target-sdk-version 35 -o app.apk
zip -j app.apk classes.dex
zipalign 4 app.apk phone.apk
keytool -genkeypair -keystore test.p12 -storepass android -alias test -keyalg RSA -dname CN=Emulator
apksigner sign --ks test.p12 --ks-pass pass:android phone.apk
"$ANDROID_HOME/platform-tools/adb" -s emulator-5554 install phone.apk
