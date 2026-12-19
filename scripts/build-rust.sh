#!/bin/bash
# Builds the Rust core static libraries for iOS (device + simulator),
# generates UniFFI Swift bindings, and assembles them for linking.
# Output: ios/Generated/Swift/YoaCore.swift and ios/Generated/rust/<sdk>/libyoa_core.a
# Prereqs: rustup targets aarch64-apple-ios, aarch64-apple-ios-sim.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$REPO_ROOT/rust"
GEN_DIR="$REPO_ROOT/ios/Generated"
CONFIGURATION="${CONFIGURATION:-Release}"
PROFILE="release"
if [ "$CONFIGURATION" = "Debug" ]; then PROFILE="debug"; fi
# Allow env override (CI release builds use Release)
if [ -n "${RUST_PROFILE:-}" ]; then PROFILE="$RUST_PROFILE"; fi

cd "$RUST_DIR"

TARGETS="aarch64-apple-ios aarch64-apple-ios-sim"
for t in $TARGETS; do
  rustup target add "$t" 2>/dev/null || true
  cargo build -p yoa-core --target "$t" --profile "$PROFILE"
done

mkdir -p "$GEN_DIR/rust/iphoneos" "$GEN_DIR/rust/iphonesimulator" "$GEN_DIR/Swift"
cp "target/aarch64-apple-ios/$PROFILE/libyoa_core.a"     "$GEN_DIR/rust/iphoneos/libyoa_core.a"
cp "target/aarch64-apple-ios-sim/$PROFILE/libyoa_core.a" "$GEN_DIR/rust/iphonesimulator/libyoa_core.a"

# Regenerate UniFFI bindings from the device static library.
BINDGEN_TMP="$GEN_DIR/bindgen"
rm -rf "$BINDGEN_TMP" && mkdir -p "$BINDGEN_TMP"
cargo run -p yoa-core --bin uniffi-bindgen -- \
  generate --library "target/aarch64-apple-ios/$PROFILE/libyoa_core.a" \
  --language swift --out-dir "$BINDGEN_TMP" --no-format >/dev/null
cp "$BINDGEN_TMP/yoa_core.swift" "$GEN_DIR/Swift/YoaCore.swift"
cp "$BINDGEN_TMP/yoa_coreFFI.h"  "$GEN_DIR/Swift/yoa_coreFFI.h"

echo "build-rust.sh: OK"
echo "  swift bindings: $GEN_DIR/Swift/YoaCore.swift"
echo "  device lib:     $GEN_DIR/rust/iphoneos/libyoa_core.a"
echo "  sim lib:        $GEN_DIR/rust/iphonesimulator/libyoa_core.a"
