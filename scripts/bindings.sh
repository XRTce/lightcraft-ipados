#!/usr/bin/env bash
# Only the bridge's Swift bindings, on any system: build/bindings. For typecheck.sh.
set -euo pipefail
cd "$(dirname "$0")/../bridge"
out=$PWD/../build/bindings
rm -rf "$out" && mkdir -p "$out"
cargo build --locked --lib
cargo run --locked -p lightcraft-ipad-bindgen --bin uniffi-bindgen -- \
  generate --no-format --language swift --config uniffi.toml --out-dir "$out" "${CARGO_TARGET_DIR:-$PWD/target}/debug/liblightcraft_ipad.a"
mv -f "$out"/*.modulemap "$out/module.modulemap"
