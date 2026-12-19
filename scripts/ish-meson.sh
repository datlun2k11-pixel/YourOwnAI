#!/bin/bash
# Runs iSH's own meson/ninja build with SRCROOT pointing at the ish
# submodule (xcode-meson.sh assumes it lives in the iSH repo itself).
set -e

# The vDSO builds a Linux ELF with -fuse-ld=lld: expose Homebrew's lld.
# Append (never prepend) — meson must still pick Apple's clang, which knows
# the iOS SDK; brew clang does not.
for P in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin; do
  if [ -d "$P" ]; then
    export PATH="$PATH:$P"
    break
  fi
done

ISH_ROOT="$SRCROOT/ish"
export SRCROOT="$ISH_ROOT"
export GUEST_ARCH="${GUEST_ARCH:-arm64}"

"$ISH_ROOT/app/xcode-meson.sh"
cd "$MESON_BUILD_DIR"
"$ISH_ROOT/app/xcode-ninja.sh" $NINJA_TARGETS
