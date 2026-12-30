#!/usr/bin/env bash
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && "$SAFARI_DEVICE" == latest ]]
udid=$(python3 -c 'import json; print(json.load(open("_build/safari/device.json"))["udid"])')
app="$RUNNER_TEMP/PhoneRaw.app"
mkdir "$app"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>test.moondng.phone</string>
<key>CFBundleExecutable</key><string>PhoneRaw</string>
<key>CFBundleName</key><string>PhoneRaw</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
<key>UILaunchScreen</key><dict/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSPhotoLibraryUsageDescription</key><string>Open a test ProRAW in the simulator</string>
<key>UIFileSharingEnabled</key><true/>
<key>LSSupportsOpeningDocumentsInPlace</key><true/>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator clang -target "$(uname -m)-apple-ios17.0-simulator" -fobjc-arc \
  -framework UIKit -framework WebKit -framework Foundation "$(dirname "$0")/PhoneRaw.m" -o "$app/PhoneRaw"
codesign -s - --force "$app"
xcrun simctl bootstatus "$udid" | tail -10
xcrun simctl install "$udid" "$app"
docs="$(xcrun simctl get_app_container "$udid" test.moondng.phone data)/Documents"
mkdir -p "$docs"
cp _build/site/samples/4264.dng "$docs/4264.dng"
shasum -a 256 "$docs/4264.dng"
if xcrun simctl addmedia "$udid" "$docs/4264.dng"; then
  find "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Media/DCIM" -iname '*.dng' -exec shasum -a 256 {} +
else
  echo "simctl could not import the DNG. Keep testing Files." | tee _build/safari/addmedia-failed.txt
fi
