#!/usr/bin/env bash
# Build the Rust bridge: Swift bindings in build/Generated and build/LightCraftBridgeFFI.xcframework.
#   build-bridge.sh sim|device|all
set -euo pipefail
cd "$(dirname "$0")/.."
export IPHONEOS_DEPLOYMENT_TARGET=26.0
# The simulator runs the Mac's own architecture; CI may be an Intel Mac.
case $(uname -m) in arm64) sim=aarch64-apple-ios-sim ;; *) sim=x86_64-apple-ios ;; esac
case "${1:-sim}" in
  sim) targets=("$sim") ;;
  device) targets=(aarch64-apple-ios) ;;
  all) targets=(aarch64-apple-ios "$sim") ;;
  *) echo "usage: $0 sim|device|all" >&2; exit 2 ;;
esac
rustup target add "${targets[@]}"

out=$PWD/build
target_dir=${CARGO_TARGET_DIR:-$PWD/bridge/target}
rm -rf "$out/Generated" "$out/headers" "$out/LightCraftBridgeFFI.xcframework"
mkdir -p "$out/Generated" "$out/headers"
libraries=()
cd bridge
# An app for others does not tell which folders it was built in.
export CARGO_TARGET_AARCH64_APPLE_IOS_RUSTFLAGS="--remap-path-prefix=$(dirname "$PWD")=lightcraft-ipados --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo --remap-path-prefix=${RUSTUP_HOME:-$HOME/.rustup}=rustup"
for t in "${targets[@]}"; do
  # Always release: a debug engine is too slow to judge anything by. Only the static library: no iOS dylib link.
  cargo rustc --locked --release --lib --crate-type staticlib --target "$t"
  libraries+=(-library "$target_dir/$t/release/liblightcraft_ipad.a" -headers "$out/headers")
done
cargo run --locked --release -p lightcraft-ipad-bindgen --bin uniffi-bindgen -- \
  generate --no-format --language swift --config uniffi.toml --out-dir "$out/Generated" "$target_dir/${targets[0]}/release/liblightcraft_ipad.a"
mv "$out/Generated"/*.h "$out/headers/"
mv "$out/Generated"/*.modulemap "$out/headers/module.modulemap"
xcodebuild -create-xcframework "${libraries[@]}" -output "$out/LightCraftBridgeFFI.xcframework"
