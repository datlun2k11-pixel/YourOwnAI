#!/bin/bash
# Runs iSH's own meson/ninja build with SRCROOT pointing at the ish
# submodule (xcode-meson.sh assumes it lives in the iSH repo itself).
set -e

# iSH links with -fuse-ld=lld (brew llvm); make Homebrew's LLVM visible.
for P in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin; do
  if [ -d "$P" ]; then
    export PATH="$P:$PATH"
    break
  fi
done

ISH_ROOT="$SRCROOT/ish"
export SRCROOT="$ISH_ROOT"
export GUEST_ARCH="${GUEST_ARCH:-arm64}"

"$ISH_ROOT/app/xcode-meson.sh"
cd "$MESON_BUILD_DIR"
"$ISH_ROOT/app/xcode-ninja.sh" $NINJA_TARGETS
