#!/usr/bin/env bash
# Build and run only some tests, and print what failed. macOS only.
#   SIMULATOR="iPad mini (A20 Pro)" scripts/test-some.sh LightCraftPadTests LightCraftPadUITests/ToolsTests …
# Screenshots land in build/some/shots, named after their attachment. Without arguments: all unit tests.
set -uo pipefail
cd "$(dirname "$0")/.."
device=${SIMULATOR:-iPad Air 13-inch (M4)}
[ $# -gt 0 ] || set -- LightCraftPadTests
only=(); for t in "$@"; do only+=("-only-testing:$t"); done
out=build/some; rm -rf "$out"; mkdir -p "$out/shots"
xcodegen generate --quiet --spec App/project.yml --project App
status=0
xcodebuild test -project App/LightCraftPad.xcodeproj -scheme LightCraftPad -destination "platform=iOS Simulator,name=$device" \
  -derivedDataPath build/DerivedData -resultBundlePath "$out/tests.xcresult" CODE_SIGN_IDENTITY=- -quiet \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 180 "${only[@]}" >"$out/log" 2>&1 || status=$?
grep 'error:' "$out/log" | cut -c1-400 | sort -u | head -30
xcrun xcresulttool get test-results summary --path "$out/tests.xcresult" --compact | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(d["result"], "passed", d["passedTests"], "failed", d["failedTests"], "skipped", d["skippedTests"])
for f in d["testFailures"]: print("  ", f["testIdentifierString"], f["failureText"][:600])'
xcrun xcresulttool export attachments --path "$out/tests.xcresult" --output-path "$out/raw" >/dev/null 2>&1
python3 - "$out" <<'P'
import json, os, subprocess, sys
out = sys.argv[1]
if os.path.exists(f"{out}/raw/manifest.json"):
    for t in json.load(open(f"{out}/raw/manifest.json")):
        for a in t["attachments"]:
            if a["exportedFileName"].endswith(".png"):
                to = f"{out}/shots/{a['suggestedHumanReadableName'].split('_')[0]}.png"
                subprocess.run(["sips", "-Z", "1100", f"{out}/raw/{a['exportedFileName']}", "--out", to], capture_output=True)
                print("screenshot", to)
P
exit $status
