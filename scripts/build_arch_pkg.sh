#!/usr/bin/env bash
#
# Builds an Arch Linux package from an already-built Ecilaes Linux bundle.
#
# The bundle can be given as a release tarball (what CI uploads) or as a
# `flutter build linux` bundle directory (what a local build leaves behind).
#
# Usage:
#   scripts/build_arch_pkg.sh [--tarball <path>] [--bundle <path>] \
#                             [--version <ver>] [--arch <arch>] \
#                             [--pkgrel <n>] [--output <dir>]
#
#   --tarball   Release tarball from build_all.sh (Ecilaes-<ver>-<arch>.tar.gz)
#   --bundle    Bundle directory (default: build/linux/<flutter-arch>/release/bundle)
#   --version   Package version (default: pubspec.yaml)
#   --arch      Package architecture, x86_64 or aarch64 (default: host)
#   --pkgrel    Arch package release number (default: 1)
#   --output    Directory for the .pkg.tar.zst (default: build/release)
#
# The package installs the bundle under /opt/ecilaes, symlinks
# /usr/bin/ecilaes, and adds a desktop entry plus a hicolor icon.
#
# makepkg refuses to run as root. Inside a rootfs (CI), run it as a regular
# user; the package itself is written with fakeroot.

set -euo pipefail

show_help() {
  sed -n '2,${/^#/!q;s/^#\{0,1\} \{0,1\}//p;}' "${BASH_SOURCE[0]}"
}

die() {
  echo "error: $*" >&2
  exit 1
}

TARBALL=""
BUNDLE=""
VERSION=""
TARGET_ARCH=""
PKGREL="1"
OUTPUT_DIR=""

while [ $# -gt 0 ]; do
  case "$1" in
    --tarball) TARBALL="${2:?--tarball needs a path}"; shift ;;
    --bundle)  BUNDLE="${2:?--bundle needs a path}"; shift ;;
    --version) VERSION="${2:?--version needs a value}"; shift ;;
    --arch)    TARGET_ARCH="${2:?--arch needs a value}"; shift ;;
    --pkgrel)  PKGREL="${2:?--pkgrel needs a value}"; shift ;;
    --output)  OUTPUT_DIR="${2:?--output needs a path}"; shift ;;
    -h|--help) show_help; exit 0 ;;
    *) die "unknown argument '$1'" ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "$(id -u)" -eq 0 ]; then
  die "makepkg must run as a regular user, not root"
fi

command -v makepkg >/dev/null 2>&1 || die "makepkg not found (install pacman)"

if [ -z "$VERSION" ]; then
  VERSION="$(grep '^version:' "$ROOT/pubspec.yaml" | awk '{print $2}' | tr -d ' ')"
  [ -n "$VERSION" ] || die "could not read the version from pubspec.yaml"
fi

if [ -z "$TARGET_ARCH" ]; then
  case "$(uname -m)" in
    x86_64|amd64)  TARGET_ARCH="x86_64" ;;
    aarch64|arm64) TARGET_ARCH="aarch64" ;;
    *) die "unsupported host architecture '$(uname -m)'; pass --arch" ;;
  esac
fi

case "$TARGET_ARCH" in
  x86_64|aarch64) ;;
  *) die "unsupported package architecture '$TARGET_ARCH' (x86_64 or aarch64)" ;;
esac

if [ -z "$TARBALL" ] && [ -z "$BUNDLE" ]; then
  case "$TARGET_ARCH" in
    x86_64)  BUNDLE="$ROOT/build/linux/x64/release/bundle" ;;
    aarch64) BUNDLE="$ROOT/build/linux/arm64/release/bundle" ;;
  esac
  echo "==> No --tarball/--bundle given; using $BUNDLE"
fi

[ -z "$OUTPUT_DIR" ] && OUTPUT_DIR="$ROOT/build/release"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ecilaes-archpkg.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Stage the bundle: either unpack the release tarball or copy the local bundle
# ---------------------------------------------------------------------------
mkdir -p "$WORK/bundle"

if [ -n "$TARBALL" ]; then
  [ -f "$TARBALL" ] || die "tarball not found: $TARBALL"
  echo "==> Extracting $TARBALL"
  mkdir -p "$WORK/extract"
  tar -xzf "$TARBALL" -C "$WORK/extract"
  top="$(find "$WORK/extract" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [ -n "$top" ] || die "tarball has no top-level directory"
  cp -a "$top/." "$WORK/bundle/"
else
  [ -d "$BUNDLE" ] || die "bundle not found: $BUNDLE"
  echo "==> Using bundle $BUNDLE"
  cp -a "$BUNDLE/." "$WORK/bundle/"
fi

[ -x "$WORK/bundle/ecilaes" ] || die "staged bundle has no ecilaes executable"
[ -d "$WORK/bundle/data" ] || die "staged bundle has no data directory"

# A release tarball built by build_all.sh is already stripped of the x86_64
# libcurl.so that flutter_curl ships; a local bundle may still carry it.
rm -f "$WORK/bundle/lib/libcurl.so"

# ---------------------------------------------------------------------------
# Package metadata
# ---------------------------------------------------------------------------
cat > "$WORK/ecilaes.desktop" <<'DESKTOP_EOF'
[Desktop Entry]
Name=Ecilaes
Comment=A local/streaming, cross-platform music player
Exec=ecilaes
Icon=ecilaes
Type=Application
Categories=AudioVideo;Music;Player;
Terminal=false
StartupWMClass=com.example.ecilaes
DESKTOP_EOF

cp "$ROOT/assets/icons/ic_launcher.png" "$WORK/ecilaes.png"
cp "$ROOT/LICENSE" "$WORK/LICENSE"

cat > "$WORK/PKGBUILD" <<PKGBUILD
pkgname=ecilaes
pkgver=${VERSION}
pkgrel=${PKGREL}
pkgdesc='A local/streaming, cross-platform music player'
arch=('${TARGET_ARCH}')
url='https://github.com/HxprLee/ecilaes'
license=('GPL-3.0-only')
depends=('gtk3' 'alsa-lib' 'hicolor-icon-theme')
options=(!strip !debug)

package() {
  install -d "\$pkgdir/opt/ecilaes"
  cp -a "\$startdir/bundle/." "\$pkgdir/opt/ecilaes/"

  install -d "\$pkgdir/usr/bin"
  ln -s /opt/ecilaes/ecilaes "\$pkgdir/usr/bin/ecilaes"

  install -Dm644 "\$startdir/ecilaes.desktop" \
    "\$pkgdir/usr/share/applications/ecilaes.desktop"
  install -Dm644 "\$startdir/ecilaes.png" \
    "\$pkgdir/usr/share/icons/hicolor/1024x1024/apps/ecilaes.png"
  install -Dm644 "\$startdir/LICENSE" \
    "\$pkgdir/usr/share/licenses/ecilaes/LICENSE"
}
PKGBUILD

# The bundle is prebuilt, so makepkg only has to archive it: no strip, no
# debug package, no compiler. CARCH is set explicitly so a host makepkg can
# package for a foreign architecture (the CI rootfs matches natively).
cat > "$WORK/makepkg.conf" <<CONF
CARCH="${TARGET_ARCH}"
CHOST="${TARGET_ARCH}-unknown-linux-gnu"
CPPFLAGS=""
CFLAGS=""
CXXFLAGS=""
LDFLAGS=""
BUILDENV=(!distcc !color !ccache !check)
OPTIONS=(!strip !debug !lto)
PKGEXT='.pkg.tar.zst'
SRCEXT='.src.tar.gz'
COMPRESSZST=(zstd -c -T0 -)
PKGDEST="${OUTPUT_DIR}"
CONF

# ---------------------------------------------------------------------------
# Build the package
# ---------------------------------------------------------------------------
echo "==> Building ecilaes ${VERSION}-${PKGREL} for ${TARGET_ARCH}"
( cd "$WORK" && makepkg --config "$WORK/makepkg.conf" --nodeps --noconfirm --force )

PKG_FILE="$OUTPUT_DIR/ecilaes-${VERSION}-${PKGREL}-${TARGET_ARCH}.pkg.tar.zst"
[ -f "$PKG_FILE" ] || die "makepkg finished but $PKG_FILE is missing"

echo "==> Arch package created at: $PKG_FILE"
ls -lh "$PKG_FILE"
