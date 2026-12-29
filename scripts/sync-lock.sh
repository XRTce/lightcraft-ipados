#!/usr/bin/env bash
# Reseed the bridge's Cargo.lock from LightCraft's, so the app ships the versions LightCraft tested.
# Run after moving engine/ (update-engine.sh does it).
set -euo pipefail
cd "$(dirname "$0")/.."
cp engine/Cargo.lock bridge/Cargo.lock
cargo metadata --manifest-path bridge/Cargo.toml --format-version 1 >/dev/null
