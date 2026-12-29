#!/usr/bin/env python3
"""Print what the performance tests measured, as a table: metrics.py build/tests.xcresult [out.json]
CI keeps the output as an artifact. Numbers from a simulator say how one build compares with another on the same machine,
not how fast an iPad is."""

import json
import statistics
import subprocess
import sys

found = json.loads(subprocess.run(
    ["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", sys.argv[1], "--compact"], check=True, capture_output=True).stdout)
rows = [
    {"test": test["testIdentifier"], "device": run["device"]["deviceName"], "metric": m["displayName"], "unit": m["unitOfMeasurement"],
     "values": m["measurements"]}
    for test in found for run in test["testRuns"] for m in run["metrics"] if m["measurements"]
]
print("| Test | Metric | Median | Worst | Unit |\n|---|---|---|---|---|")
for r in rows:
    print(f"| {r['test']} | {r['metric']} | {statistics.median(r['values']):.3f} | {max(r['values']):.3f} | {r['unit']} |")
if len(sys.argv) > 2:
    json.dump(rows, open(sys.argv[2], "w"), indent=1)
