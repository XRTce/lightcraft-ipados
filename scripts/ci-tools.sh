#!/usr/bin/env bash
# XcodeGen for CI, from its release: Homebrew compiles it from source on Intel Macs, which takes nine minutes.
set -euo pipefail
xcodebuild -version
version=2.49.1
sha=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
cd "$RUNNER_TEMP"
curl -fsSL --retry 3 -o xcodegen.zip "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$sha  xcodegen.zip" | shasum -a 256 -c -
unzip -qo xcodegen.zip
echo "$RUNNER_TEMP/xcodegen/bin" >> "$GITHUB_PATH"
