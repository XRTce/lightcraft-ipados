#!/usr/bin/env bash
# For CI: the newest Xcode 27 on the machine, and XcodeGen from its release, which is quicker than Homebrew.
set -euo pipefail
xcode=$(ls -d /Applications/Xcode_27*.app | grep -vi beta | sort -V | tail -1)
echo "DEVELOPER_DIR=$xcode/Contents/Developer" >> "$GITHUB_ENV"
echo "$xcode"
version=2.49.1
sha=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
cd "$RUNNER_TEMP"
curl -fsSL --retry 3 -o xcodegen.zip "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$sha  xcodegen.zip" | shasum -a 256 -c -
unzip -qo xcodegen.zip
echo "$RUNNER_TEMP/xcodegen/bin" >> "$GITHUB_PATH"
