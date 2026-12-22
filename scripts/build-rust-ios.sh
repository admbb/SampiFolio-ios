#!/usr/bin/env bash
set -euo pipefail

# Builds SampiFolioCore.xcframework for iPadOS 16.0+ (device, simulator, or both).
# Usage:
#   bash scripts/build-rust-ios.sh --sim-only
#   bash scripts/build-rust-ios.sh --device-only
#   bash scripts/build-rust-ios.sh --all

MODE="${1:---all}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$ROOT_DIR/rust-core/Cargo.toml"
HEADERS_DIR="$ROOT_DIR/rust-core/crates/sf-ffi/include"
OUT_DIR="$ROOT_DIR/ios-app/Frameworks"
XCFRAMEWORK="$OUT_DIR/SampiFolioCore.xcframework"

mkdir -p "$OUT_DIR"
rm -rf "$XCFRAMEWORK"

ARGS=()

if [[ "$MODE" == "--sim-only" || "$MODE" == "--all" ]]; then
  echo "==> Building Rust core for aarch64-apple-ios-sim (Release)"
  cargo build --manifest-path "$MANIFEST" -p sf-ffi --target aarch64-apple-ios-sim --release --locked
  ARGS+=(-library "$ROOT_DIR/rust-core/target/aarch64-apple-ios-sim/release/libsampifolio_core.a" -headers "$HEADERS_DIR")
fi

if [[ "$MODE" == "--device-only" || "$MODE" == "--all" ]]; then
  echo "==> Building Rust core for aarch64-apple-ios (Release)"
  cargo build --manifest-path "$MANIFEST" -p sf-ffi --target aarch64-apple-ios --release --locked
  ARGS+=(-library "$ROOT_DIR/rust-core/target/aarch64-apple-ios/release/libsampifolio_core.a" -headers "$HEADERS_DIR")
fi

echo "==> Packaging $XCFRAMEWORK"
xcodebuild -create-xcframework "${ARGS[@]}" -output "$XCFRAMEWORK"
ls -la "$XCFRAMEWORK"
