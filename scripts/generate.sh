#!/usr/bin/env bash
# Everything Xcode needs, from a clean checkout: the bridge, then the project. macOS only.
#   generate.sh [sim|device|all]
set -euo pipefail
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "missing xcodegen: brew install xcodegen" >&2; exit 1; }
./build-bridge.sh "${1:-sim}"
./licenses.py
./engine-texts.py
xcodegen generate --spec ../App/project.yml --project ../App
