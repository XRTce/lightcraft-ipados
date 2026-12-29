#!/usr/bin/env bash
# Type-check the app, its tests and its UI tests against build/bindings, without building the engine. macOS only.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
out=build/typecheck
rm -rf "$out" && mkdir -p "$out"
flags=(-sdk "$sdk" -target "$(uname -m)-apple-ios26.0-simulator" -I "$out" -I build/bindings
  -F "$platform/Developer/Library/Frameworks" -I "$platform/Developer/usr/lib" -Xcc "-fmodule-map-file=$PWD/build/bindings/module.modulemap")
swiftc() { xcrun swiftc "${flags[@]}" "$@" 2>&1 | grep -E "^[^ ]*:[0-9]+:[0-9]+: (error|warning): |^error: " | sort -u | sed "s|$PWD/||" | tee -a "$out/log"; }
all() { find "$1" -name '*.swift'; }
swiftc -swift-version 5 -parse-as-library -emit-module -module-name LightCraftBridge -emit-module-path "$out/LightCraftBridge.swiftmodule" build/bindings/LightCraftBridge.swift || true
# shellcheck disable=SC2046 # (no spaces in our file names)
{
  swiftc -swift-version 6 -default-isolation MainActor -parse-as-library -enable-testing -emit-module -module-name LightCraftPad \
    -emit-module-path "$out/LightCraftPad.swiftmodule" $(all App/Sources) || true
  swiftc -swift-version 6 -default-isolation MainActor -parse-as-library -typecheck -module-name Tests \
    -plugin-path "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing" $(all App/Tests) || true
  swiftc -swift-version 6 -parse-as-library -typecheck -module-name UITests $(all App/UITests) App/Tests/TestMedia.swift || true
}
if grep -q 'error: ' "$out/log"; then echo "--- $(grep -c 'error: ' "$out/log") errors"; exit 1; fi
[ -f "$out/LightCraftPad.swiftmodule" ] || { echo "the compiler did not finish"; exit 1; }
echo "OK"
