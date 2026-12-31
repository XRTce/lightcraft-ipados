#!/usr/bin/env bash
# Run tests of an app that is already built (build/products.tgz or build/DerivedData). For CI; on your Mac use test-some.sh.
#   test-built.sh LightCraftPadTests LightCraftPadUITests/ToolsTests …
# DEVICE is which simulator, as a pattern: the newest that fits. PhoneTests need DEVICE='iPhone [0-9]+ Pro'.
# A failed test is tried once more, and each has 15 minutes, as simulators on shared Macs are slow. Results and screenshots: build/results.
set -uo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products
[ -f build/products.tgz ] && mkdir -p build/DerivedData/Build && tar -C build/DerivedData/Build -xzf build/products.tgz
run=$(ls "$products"/*.xctestrun | head -1)
device=${SIMULATOR:-$(xcrun simctl list devices available | grep -oE "    ${DEVICE:-iPad Air 13-inch \(M[0-9]+\)} \(" | sed -E "s/^ +| \($//g" | sort -V | tail -1)}
[ -n "$device" ] || { echo "no such simulator" >&2; exit 1; }
# iPadOS 26 can crash in the deinit Swift writes for a class of the main actor. (ResourceBundleClass is Xcode's, and never made.)
app=$(ls -d "$products"/*-iphonesimulator/LightCraftPad.app | head -1)
bad=$(for code in "$app"/*.debug.dylib "$app"/PlugIns/*.appex/*.debug.dylib; do xcrun otool -tV "$code"; done | awk '/^_\$s.*:$/{f=$0} /deinitOnExecutor/{print f}' | sort -u | xcrun swift-demangle | sed 's/.* ---> //' | grep -v ResourceBundleClass)
[ -z "$bad" ] || { echo "error: these classes need \`nonisolated deinit {}\`:"; echo "$bad"; exit 1; }
only=(); for t in "$@"; do only+=("-only-testing:$t"); done
rm -rf build/results; mkdir -p build/results
status=0
xcodebuild test-without-building -xctestrun "$run" -destination "platform=iOS Simulator,name=$device" \
  -resultBundlePath build/results/tests.xcresult -test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 900 \
  -retry-tests-on-failure -test-iterations 2 "${only[@]}" >build/results/log 2>&1 || status=$?
grep 'error:' build/results/log | cut -c1-400 | sort -u | head -30
xcrun xcresulttool get test-results summary --path build/results/tests.xcresult --compact | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(d["result"], "passed", d["passedTests"], "failed", d["failedTests"], "skipped", d["skippedTests"])
for f in d["testFailures"]: print("  ", f["testIdentifierString"], f["failureText"][:600])' | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
echo "The slowest tests:"
grep -oE "Test Case .*(passed|failed) \([0-9.]+ seconds\)" build/results/log | sed -E "s/Test Case '-\[(.*)\]' (.*) \((.*) seconds\)/\3 \1 \2/" | sort -rn | head -8
# Where a failed test stopped.
[ $status = 0 ] || awk '/^Test Case .* started/ { n = 0 } /^ +t = +[0-9.]+s [A-Z]/ && !/Ignoring failure/ { step[n++ % 12] = $0 }
  /^Test Case .* failed|exceeded execution time/ { print "--- " $0; for (i = (n > 12 ? n - 12 : 0); i < n; i++) print step[i % 12]; n = 0 }' build/results/log | cut -c1-200 | head -80
# What the app said when it ended by itself.
[ $status = 0 ] || python3 - <<'PY'
import glob, json, os
for path in sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/LightCraftPad*.ips")), key=os.path.getmtime)[-2:]:
    with open(path) as f:
        f.readline()
        d = json.load(f)
    print("---", os.path.basename(path), d.get("exception"), d.get("termination"), d.get("asi"))
    images = d.get("usedImages", [])
    frames = d.get("lastExceptionBacktrace") or d["threads"][d.get("faultingThread", 0)]["frames"]
    for f in frames[:40]:
        print("  ", images[f["imageIndex"]].get("name", "?"), f.get("symbol", hex(f["imageOffset"])), f.get("sourceFile", ""), f.get("sourceLine", ""))
PY
exit $status
