#!/usr/bin/env bash
# Everything on your own Mac with one command, from any state of the checkout. Needs Xcode 26.4 or newer and Homebrew.
#   mac.sh test   build, run all tests in the iPad simulator, show the screenshots
#   mac.sh open   build for your iPad and open the project in Xcode: pick your team once, press Run
#   mac.sh ipa    build the unsigned .ipa and show it in Finder
set -euo pipefail
cd "$(dirname "$0")/.."
what=${1:-test}
case $what in test|open|ipa) ;; *) sed -n '2,5s/^# *//p' "$0"; exit 2 ;; esac

xcodebuild -version >/dev/null 2>&1 || {
  echo "Install Xcode from the App Store, open it once, then: sudo xcode-select -s /Applications/Xcode.app" >&2; exit 1; }
command -v brew >/dev/null || { echo "Install Homebrew first: https://brew.sh" >&2; exit 1; }
command -v xcodegen >/dev/null || brew install xcodegen
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
export PATH="$PATH:$(brew --prefix)/opt/rustup/bin" # Homebrew does not link it
command -v rustup >/dev/null || brew install rustup
rustup toolchain list | grep -q '^stable' || rustup toolchain install stable --profile minimal
export RUSTUP_TOOLCHAIN=stable

# Keep the whole output; when something fails, put the part worth sending on the clipboard.
mkdir -p build
log=build/mac.log
exec > >(tee "$log") 2>&1
report() {
  status=$?
  [ $status = 0 ] && return
  set +e
  sleep 1 # let tee finish
  { grep -E 'error(\[E[0-9]+\])?:|Testing failed|TEST FAILED|"testFailures"' "$log" | cut -c1-6000 | sort -u | head -40; grep -Ev '^(Failed frontend|/Applications/)' "$log" | tail -15 | cut -c1-3000; } | pbcopy
  echo "The errors are on your clipboard. Everything: $log"
}
trap report EXIT

case $what in
  test)
    xcrun simctl list devices available | grep -q 'iPad Air' || xcodebuild -downloadPlatform iOS
    scripts/generate.sh sim
    status=0; scripts/test-app.sh || status=$?
    open build/screenshots || true
    [ $status = 0 ] && echo "All tests passed." || echo "Tests failed. Details: open build/tests.xcresult"
    exit $status ;;
  open) scripts/generate.sh device; open App/LightCraftPad.xcodeproj ;;
  ipa) scripts/build-ipa.sh; open -R build/LightCraftPad-unsigned.ipa ;;
esac
