#!/bin/bash
# Builds the sd-server Metal sidecar from a pinned stable-diffusion.cpp commit.
#
# This script needs the network (git clone). The binary it produces does not:
# it is built without TLS, which leaves upstream's model downloader out.
set -euo pipefail

REPO_URL="https://github.com/leejet/stable-diffusion.cpp"
PINNED_TAG="master-1307-0a45f1e"
PINNED_COMMIT="0a45f1ec4c4dde81ac8fe1b231bed42756498649"
DEPLOYMENT_TARGET="14.0"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/build/engine/stable-diffusion.cpp"
OUT="$ROOT/build/engine/out"
DEST="$ROOT/App/Resources/bin/sd-server"

die() { echo "error: $*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "macOS is required."
[[ "$(uname -m)" == "arm64" ]] || die "an Apple Silicon Mac is required."
xcode-select -p >/dev/null 2>&1 || die "Xcode Command Line Tools are missing. Run: xcode-select --install"
command -v git >/dev/null || die "git is missing. Run: xcode-select --install"
command -v cmake >/dev/null || die "cmake is missing. Run: brew install cmake"

if [[ ! -d "$SRC/.git" ]]; then
  mkdir -p "$(dirname "$SRC")"
  git clone --quiet --filter=blob:none --no-checkout "$REPO_URL" "$SRC"
fi
git -C "$SRC" cat-file -e "$PINNED_COMMIT^{commit}" 2>/dev/null || git -C "$SRC" fetch --quiet origin
git -C "$SRC" checkout --quiet --detach "$PINNED_COMMIT"
# Only ggml is needed: WebP, WebM and the web UI are all switched off below.
git -C "$SRC" submodule --quiet update --init ggml
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$PINNED_COMMIT" ]] || die "engine source is not at the pinned commit."
[[ -z "$(git -C "$SRC" status --porcelain)" ]] || die "engine source has local changes: $SRC"

echo "Building sd-server $PINNED_TAG ($PINNED_COMMIT)"
# GGML_NATIVE=OFF keeps the binary usable on every M-series chip, not just the build machine's.
# The prefix map keeps this machine's folder names (and so the user name) out of the binary.
PREFIX_MAP="-ffile-prefix-map=$SRC=sdcpp -ffile-prefix-map=$OUT=out"
cmake -S "$SRC" -B "$OUT" \
  -DCMAKE_C_FLAGS="$PREFIX_MAP" \
  -DCMAKE_CXX_FLAGS="$PREFIX_MAP" \
  -DCMAKE_OBJC_FLAGS="$PREFIX_MAP" \
  -DCMAKE_OBJCXX_FLAGS="$PREFIX_MAP" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DSD_METAL=ON \
  -DSD_OPENSSL=OFF \
  -DSD_WEBP=OFF \
  -DSD_WEBM=OFF \
  -DSD_SERVER_BUILD_FRONTEND=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_OPENMP=OFF \
  -DGGML_METAL_EMBED_LIBRARY=ON
cmake --build "$OUT" --config Release --target sd-server --parallel "$(sysctl -n hw.ncpu)"

BIN="$OUT/bin/sd-server"
[[ -x "$BIN" ]] || die "build finished but $BIN is missing."

# Check the binary itself, not just the flags we passed.
[[ "$(lipo -archs "$BIN")" == "arm64" ]] || die "sd-server is not an arm64-only binary."
LIBS="$(otool -L "$BIN" | tail -n +2 | awk '{print $1}')"
grep -q '/Metal.framework/' <<<"$LIBS" || die "sd-server is not linked against Metal."
if grep -vE '^(/System/Library/|/usr/lib/)' <<<"$LIBS"; then
  die "sd-server links the non-system libraries listed above, so it would not run on other Macs."
fi
if grep -qiE 'ssl|crypto|CFNetwork|curl' <<<"$LIBS"; then
  die "sd-server links a TLS or HTTP client library. The engine must not have one."
fi

mkdir -p "$(dirname "$DEST")"
cp "$BIN" "$DEST"
strip "$DEST"
if strings "$DEST" | grep -qF "$ROOT"; then
  die "sd-server contains local paths ($ROOT)."
fi
codesign --force --sign - "$DEST"

echo
echo "Engine:  $DEST ($(du -h "$DEST" | cut -f1 | tr -d ' '))"
echo "Commit:  $PINNED_COMMIT"
echo "SHA-256: $(shasum -a 256 "$DEST" | cut -d' ' -f1)"
