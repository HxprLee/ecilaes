#!/usr/bin/env bash
# Builds the fouca Rust library and places it where the Flutter app expects it.
#
# Usage:
#   scripts/build_fouca.sh [debug|release]
#
# The default is `release`. The library lands in:
#   - Linux:   build/linux/.../bundle/lib/libfouca.so
#   - Windows: build/windows/.../runner/Release/fouca.dll
#
# FRB's loader looks for `libfouca.so` next to the executable when packaged,
# and in `rust/fouca/target/release/` during development.

set -euo pipefail

PROFILE="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT/rust/fouca"

if ! command -v cargo >/dev/null 2>&1; then
  # cargo is usually installed under ~/.cargo/bin, which is not always on PATH.
  if [ -f "$HOME/.cargo/bin/cargo" ]; then
    export PATH="$HOME/.cargo/bin:$PATH"
  else
    echo "error: cargo not found. Install Rust from https://rustup.rs" >&2
    exit 1
  fi
fi

echo "==> Building fouca ($PROFILE)"
if [ "$PROFILE" = "release" ]; then
  cargo build --manifest-path "$CRATE/Cargo.toml" --release 2>&1 | tail -5
else
  cargo build --manifest-path "$CRATE/Cargo.toml" 2>&1 | tail -5
fi

LIB_DIR="$CRATE/target/$PROFILE"
case "$(uname -s)" in
  Linux)  LIB_NAME="libfouca.so" ;;
  Darwin) LIB_NAME="libfouca.dylib" ;;
  *)      LIB_NAME="fouca.dll" ;;
esac

if [ ! -f "$LIB_DIR/$LIB_NAME" ]; then
  echo "error: expected $LIB_DIR/$LIB_NAME but it was not produced" >&2
  exit 1
fi

echo "==> Built $LIB_DIR/$LIB_NAME"

# Copy into the Flutter bundle when one exists, so the packaged app finds it.
found_bundle=0
for bundle in "$ROOT"/build/linux/*/*/bundle "$ROOT"/build/windows/*/*/runner; do
  [ -d "$bundle" ] || continue
  mkdir -p "$bundle/lib"
  cp "$LIB_DIR/$LIB_NAME" "$bundle/lib/"
  echo "==> Copied to $bundle/lib/$LIB_NAME"
  found_bundle=1
done

if [ "$found_bundle" -eq 0 ]; then
  echo "==> No Flutter bundle found; run 'flutter build linux' first to package the library."
fi
