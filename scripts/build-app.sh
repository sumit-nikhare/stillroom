#!/bin/bash
# Builds build/app.noindex/Stillroom.app for Apple Silicon. Run scripts/build-engine.sh first.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESOURCES="$ROOT/App/Resources"
NAME="$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' "$ROOT/App/Info.plist")"
# macOS skips folders that end in .noindex. Anywhere else, the build would show up in
# Spotlight and the Apps view as a second copy next to the installed app.
APP="$ROOT/build/app.noindex/$NAME.app"
die() { echo "error: $*" >&2; exit 1; }

[[ -x "$RESOURCES/bin/sd-server" ]] || die "the engine is missing. Run scripts/build-engine.sh first."
[[ -f "$RESOURCES/AppIcon.icns" ]] || swift "$ROOT/scripts/make-icon.swift" "$RESOURCES/AppIcon.icns"

# The prefix map keeps this machine's folder names out of the binary.
swift build --package-path "$ROOT" -c release --arch arm64 --product Stillroom -Xswiftc -file-prefix-map -Xswiftc "$ROOT=."
BINARY="$(swift build --package-path "$ROOT" -c release --arch arm64 --show-bin-path)/Stillroom"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin" "$APP/Contents/Resources/sandbox"
cp "$ROOT/App/Info.plist" "$APP/Contents/Info.plist"
cp "$BINARY" "$APP/Contents/MacOS/Stillroom"
strip -x "$APP/Contents/MacOS/Stillroom"
# Named one by one, so that nothing else in the folder can slip into a release.
cp "$RESOURCES/models.json" "$RESOURCES/AppIcon.icns" "$APP/Contents/Resources/"
# The licenses of the engine and its libraries require these to travel with it.
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
cp "$RESOURCES/sandbox/sd-server.sb" "$APP/Contents/Resources/sandbox/"
cp "$RESOURCES/bin/sd-server" "$APP/Contents/Resources/bin/"

# Inside out: the outer signature covers the inner one.
codesign --force --options runtime --sign - "$APP/Contents/Resources/bin/sd-server"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict --deep "$APP"

if find "$APP" \( -name '*.gguf' -o -name '*.safetensors' -o -name '*.ckpt' \) | grep -q .; then die "model weights ended up in the app."; fi
for binary in "$APP/Contents/MacOS/Stillroom" "$APP/Contents/Resources/bin/sd-server"; do
  [[ "$(lipo -archs "$binary")" == "arm64" ]] || die "$binary is not arm64."
  if strings "$binary" | grep -qF "$ROOT"; then die "$binary contains local paths."; fi
done
if otool -L "$APP/Contents/MacOS/Stillroom" | grep -qE 'WebKit|Sparkle'; then die "the app links a web view or updater."; fi

echo "Built $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
