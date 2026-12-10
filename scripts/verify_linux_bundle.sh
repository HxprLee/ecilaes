#!/usr/bin/env bash
#
# Verifies that the Linux release payload really targets the requested
# architecture. Used by CI after `scripts/build_all.sh`, and useful locally
# before uploading anything.
#
# Usage:
#   scripts/verify_linux_bundle.sh <x86_64|aarch64> <release-dir>

set -euo pipefail

die() {
  echo "error: $*" >&2
  exit 1
}

[ $# -eq 2 ] || die "usage: $0 <x86_64|aarch64> <release-dir>"

EXPECTED_ARCH="$1"
RELEASE_DIR="$2"

case "$EXPECTED_ARCH" in
  x86_64)  FILE_PATTERN='x86-64' ;;
  aarch64) FILE_PATTERN='aarch64' ;;
  *) die "unsupported architecture '$EXPECTED_ARCH' (x86_64 or aarch64)" ;;
esac

[ -d "$RELEASE_DIR" ] || die "release directory not found: $RELEASE_DIR"

TARBALL="$(find "$RELEASE_DIR" -maxdepth 1 -name '*.tar.gz' | head -n 1)"
APPIMAGE="$(find "$RELEASE_DIR" -maxdepth 1 -name '*.AppImage' | head -n 1)"
[ -n "$TARBALL" ] || die "no tarball in $RELEASE_DIR"
[ -n "$APPIMAGE" ] || die "no AppImage in $RELEASE_DIR"

VERIFY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ecilaes-verify.XXXXXX")"
cleanup() { rm -rf "$VERIFY_DIR"; }
trap cleanup EXIT

echo "==> Checking tarball $TARBALL"
tar -xzf "$TARBALL" -C "$VERIFY_DIR"

BUNDLE="$(find "$VERIFY_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
[ -n "$BUNDLE" ] || die "tarball has no top-level directory"

for required in ecilaes data/icudtl.dat lib/libapp.so lib/libflutter_linux_gtk.so lib/libfouca.so; do
  [ -e "$BUNDLE/$required" ] || die "tarball is missing $required"
done

[ ! -e "$BUNDLE/lib/libcurl.so" ] || die "tarball still ships libcurl.so"

fail=0
while IFS= read -r -d '' file; do
  description="$(file -b "$file")"
  if ! grep -q "$FILE_PATTERN" <<< "$description"; then
    echo "wrong architecture: $file -> $description" >&2
    fail=1
  fi
done < <(find "$BUNDLE" -type f \( -name '*.so' -o -name 'ecilaes' \) -print0)
[ "$fail" -eq 0 ] || exit 1

if ! readelf -d "$BUNDLE/ecilaes" | grep -q 'Library runpath: \[\$ORIGIN/lib\]'; then
  die "ecilaes does not have the \$ORIGIN/lib runpath"
fi

echo "==> Checking AppImage $APPIMAGE"
appimage_desc="$(file -b "$APPIMAGE")"
grep -q "$FILE_PATTERN" <<< "$appimage_desc" \
  || die "AppImage architecture is wrong: $appimage_desc"

echo "==> OK: $EXPECTED_ARCH payload"
