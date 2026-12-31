#!/usr/bin/env bash
# Build the unsigned .ipa for SideStore, AltStore or iloader: build/LightCraftPad-unsigned.ipa. macOS only.
#   build-ipa.sh [version] [build number]
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/generate.sh device
xcodebuild build -project App/LightCraftPad.xcodeproj -scheme LightCraftPad -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  MARKETING_VERSION="${1:-0.1.0}" CURRENT_PROJECT_VERSION="${2:-1}" DEPLOYMENT_POSTPROCESSING=YES STRIP_STYLE=debugging \
  CODE_SIGNING_ALLOWED=NO -quiet
rm -rf build/ipa build/LightCraftPad-unsigned.ipa
mkdir -p build/ipa/Payload
cp -R build/DerivedData/Build/Products/Release-iphoneos/LightCraftPad.app build/ipa/Payload/
# Not signed by anyone, but the signing tools read here which rights the app and its share window need.
for part in PlugIns/LightCraftShare.appex ""; do
  codesign --force --sign - --entitlements App/LightCraftPad.entitlements "build/ipa/Payload/LightCraftPad.app/$part"
done
(cd build/ipa && zip -qry ../LightCraftPad-unsigned.ipa Payload)
