#!/usr/bin/env bash
# Builds the fouca Rust library and places it where the Flutter app expects it.
#
# Usage:
#   scripts/build_fouca.sh [--debug|--release] [--target <triple>] [--android]
#
#   --debug / --release   Build profile (default: release)
#   --target <triple>    Cross-compile for a specific Rust target triple
#   --android            Cross-compile the three Android ABIs
#
# The library lands in:
#   - Linux:   build/linux/.../bundle/lib/libfouca.so
#   - Windows: build/windows/.../runner/Release/fouca.dll
#   - macOS:   build/macos/.../bundle/lib/libfouca.dylib
#   - Android: android/app/src/main/jniLibs/<abi>/libfouca.so
#
# FRB's loader looks for `libfouca.so` next to the executable when packaged,
# and in `rust/fouca/target/release/` during development.

set -euo pipefail

PROFILE="release"
TARGET=""
ANDROID=false

while [ $# -gt 0 ]; do
  case "$1" in
    --debug)   PROFILE="debug" ;;
    --release) PROFILE="release" ;;
    --target)  TARGET="${2:?--target needs a triple}"; shift ;;
    --android) ANDROID=true ;;
    -h|--help)
      # Print the header comment block, minus the leading "# " markers.
      sed -n '2,${/^#/!q;s/^#\{0,1\} \{0,1\}//p;}' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *) echo "error: unknown argument '$1'" >&2; exit 1 ;;
  esac
  shift
done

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

# `cargo-ndk` is installed into the same directory as `cargo`, which is not
# always on PATH even when `cargo` itself is (a rustup shim on the system
# PATH, for instance). The directory is added unconditionally so the
# Android build does not fail on "cargo-ndk not found".
if [ -d "$HOME/.cargo/bin" ]; then
  export PATH="$HOME/.cargo/bin:$PATH"
fi

cargo_build() {
  # cargo_build <target-triple-or-empty> <extra-cargo-args...>
  local target="$1"; shift
  if [ -n "$target" ]; then
    cargo build --manifest-path "$CRATE/Cargo.toml" --target "$target" "$@" 2>&1 | tail -5
  else
    cargo build --manifest-path "$CRATE/Cargo.toml" "$@" 2>&1 | tail -5
  fi
}

# ---------------------------------------------------------------------------
# Android — the three ABIs Flutter ships
# ---------------------------------------------------------------------------
if [ "$ANDROID" = true ]; then
  if ! command -v cargo-ndk >/dev/null 2>&1; then
    echo "error: cargo-ndk not found. Install it with 'cargo install cargo-ndk'" >&2
    exit 1
  fi

  PROFILE_FLAG=""
  [ "$PROFILE" = "release" ] && PROFILE_FLAG="--release"

  echo "==> Building fouca for Android ($PROFILE)"
  # `cargo ndk` runs `cargo metadata` in the current directory, so it has to
  # be invoked from inside the crate. The profile flag belongs *after* the
  # `build` subcommand.
  ( cd "$CRATE" && cargo ndk \
    -t arm64-v8a -t armeabi-v7a -t x86_64 \
    -o "$ROOT/android/app/src/main/jniLibs" \
    build $PROFILE_FLAG 2>&1 | tail -10 )

  for abi in arm64-v8a armeabi-v7a x86_64; do
    so="$ROOT/android/app/src/main/jniLibs/$abi/libfouca.so"
    if [ ! -f "$so" ]; then
      echo "error: expected $so but it was not produced" >&2
      exit 1
    fi
    echo "==> Wrote $so"
  done
  exit 0
fi

# ---------------------------------------------------------------------------
# Host / cross build
# ---------------------------------------------------------------------------
echo "==> Building fouca ($PROFILE${TARGET:+, for $TARGET})"
if [ "$PROFILE" = "release" ]; then
  cargo_build "$TARGET" --release
else
  cargo_build "$TARGET"
fi

LIB_DIR="$CRATE/target/$PROFILE"
[ -n "$TARGET" ] && LIB_DIR="$CRATE/target/$TARGET/$PROFILE"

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

# ---------------------------------------------------------------------------
# Copy into the Flutter bundle
# ---------------------------------------------------------------------------
# Linux and macOS: the library sits next to the executable, in `lib/`.
# Windows: `LoadLibrary` searches the *executor's* directory, so the DLL
# has to land in `runner/Release/`, not `runner/lib/`.
found_bundle=0
for bundle in "$ROOT"/build/linux/*/*/bundle "$ROOT"/build/macos/*/*/bundle; do
  [ -d "$bundle" ] || continue
  mkdir -p "$bundle/lib"
  cp "$LIB_DIR/$LIB_NAME" "$bundle/lib/"
  echo "==> Copied to $bundle/lib/$LIB_NAME"
  found_bundle=1
done

for bundle in "$ROOT"/build/windows/*/*/runner/Release; do
  [ -d "$bundle" ] || continue
  cp "$LIB_DIR/$LIB_NAME" "$bundle/"
  echo "==> Copied to $bundle/$LIB_NAME"
  found_bundle=1
done

if [ "$found_bundle" -eq 0 ]; then
  echo "==> No Flutter bundle found; run 'flutter build linux' first to package the library."
fi
