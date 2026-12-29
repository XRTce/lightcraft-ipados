#!/usr/bin/env bash
# Run the app's unit and UI tests on an iPad simulator; screenshots land in build/screenshots. macOS only.
set -euo pipefail
cd "$(dirname "$0")/.."
# The newest 13-inch iPad Air this Xcode has; SIMULATOR="iPad mini (A17 Pro)" picks another.
device=${SIMULATOR:-$(xcrun simctl list devices available | grep -oE 'iPad Air 13-inch \(M[0-9]+\)' | sort -V | tail -1)}
[ -n "$device" ] || { echo "no iPad Air simulator: xcodebuild -downloadPlatform iOS" >&2; exit 1; }
rm -rf build/tests.xcresult build/screenshots
status=0
xcodebuild test -project App/LightCraftPad.xcodeproj -scheme LightCraftPad \
  -destination "platform=iOS Simulator,name=$device" -derivedDataPath build/DerivedData \
  -resultBundlePath build/tests.xcresult CODE_SIGN_IDENTITY=- -quiet || status=$?
xcrun xcresulttool get test-results summary --path build/tests.xcresult --compact || true # says how many ran
xcrun xcresulttool export attachments --path build/tests.xcresult --output-path build/screenshots || true
exit $status
