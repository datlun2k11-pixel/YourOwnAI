#!/bin/bash
# Builds libarchive for one or both iOS SDKs into build/libarchive/<sdk>/.
# Must run OUTSIDE xcodebuild script phases — invoking xcodebuild from a
# build phase crashes the Xcode build system service (reentrancy).
# Usage: ./scripts/build-libarchive.sh [iphoneos|iphonesimulator|all]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBARCHIVE_PROJ="$REPO_ROOT/ish/deps/libarchive.xcodeproj"
OUT_ROOT="$REPO_ROOT/build/libarchive"
SDKS="${1:-all}"
if [ "$SDKS" = "all" ]; then SDKS="iphoneos iphonesimulator"; fi

for SDK in $SDKS; do
  OUT_DIR="$OUT_ROOT/$SDK"
  if [ -f "$OUT_DIR/libarchive.a" ]; then
    echo "build-libarchive.sh: $SDK already built"
    continue
  fi
  echo "build-libarchive.sh: building for $SDK"
  xcodebuild -project "$LIBARCHIVE_PROJ" -target libarchive \
    -configuration Release -sdk "$SDK" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" \
    SYMROOT="$OUT_ROOT/obj-$SDK" OBJROOT="$OUT_ROOT/obj-$SDK/obj" \
    build > /dev/null
  mkdir -p "$OUT_DIR"
  find "$OUT_ROOT/obj-$SDK" -name "libarchive.a" -exec cp {} "$OUT_DIR/libarchive.a" \;
  echo "build-libarchive.sh: $OUT_DIR/libarchive.a"
done
