#!/usr/bin/env bash
# LightCraft Link, the menu bar app for the Mac. macOS only.
#   build-mac.sh [test | <version> <build>]
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "missing xcodegen: brew install xcodegen" >&2; exit 1; }
xcodegen generate --spec mac/project.yml --project mac >/dev/null
common=(-project mac/LightCraftLink.xcodeproj -scheme LightCraftLink -derivedDataPath build/DerivedDataMac -destination "platform=macOS,arch=arm64" -quiet)
if [ "${1:-}" = test ]; then exec xcodebuild test "${common[@]}"; fi
xcodebuild build "${common[@]}" -configuration Release MARKETING_VERSION="${1:-0.1.0}" CURRENT_PROJECT_VERSION="${2:-1}" \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_STYLE=debugging
app="build/DerivedDataMac/Build/Products/Release/LightCraft Link.app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "build/LightCraftLink.zip"
echo "build/LightCraftLink.zip"
