#!/bin/bash
# Builds the app and packs it into build/Stillroom-<version>.dmg with a checksum.
# Run scripts/build-engine.sh first. The app is signed ad hoc, not notarized.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAX_MB=50
die() { echo "error: $*" >&2; exit 1; }

plist() { /usr/libexec/PlistBuddy -c "Print $1" "$ROOT/App/Info.plist"; }
NAME="$(plist CFBundleName)" VERSION="$(plist CFBundleShortVersionString)"
APP="$ROOT/build/app.noindex/$NAME.app" DMG="$ROOT/build/$NAME-$VERSION.dmg"
# A release tag must match the version people see in the app.
if [[ -n "${RELEASE_TAG:-}" && "$RELEASE_TAG" != "v$VERSION" ]]; then
  die "tag $RELEASE_TAG does not match version $VERSION in App/Info.plist."
fi

"$ROOT/scripts/build-app.sh"

WORK="$(mktemp -d)" MOUNT=""
cleanup() {
  [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -quiet || true
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir "$WORK/disk"
ditto "$APP" "$WORK/disk/$NAME.app"
cp "$ROOT/LICENSE" "$WORK/disk/LICENSE.txt"
ln -s /Applications "$WORK/disk/Applications"
rm -f "$DMG" "$DMG.sha256"
hdiutil create -quiet -volname "$NAME $VERSION" -srcfolder "$WORK/disk" -fs HFS+ -format ULFO "$DMG"

# Check the finished image, not the folder it was made from.
mkdir "$WORK/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/mount" "$DMG"
MOUNT="$WORK/mount"
codesign --verify --strict --deep "$MOUNT/$NAME.app" || die "the signature in the image is broken."
for file in Resources/bin/sd-server Resources/sandbox/sd-server.sb Resources/models.json Resources/LICENSE.txt Resources/THIRD_PARTY_NOTICES.md; do
  [[ -s "$MOUNT/$NAME.app/Contents/$file" ]] || die "$file is missing from the app."
done
# By content as well as by name: a renamed model is still a model.
while IFS= read -r -d '' file; do
  case "$file" in *.gguf | *.safetensors | *.ckpt | *.part) die "model weights in the image: $file" ;; esac
  [[ "$(head -c 4 "$file" | tr -d '\0')" != "GGUF" ]] || die "model weights in the image: $file"
done < <(find "$MOUNT/$NAME.app" -type f -print0)
hdiutil detach "$MOUNT" -quiet
MOUNT=""

SIZE_MB=$(($(stat -f %z "$DMG") / 1000000))
((SIZE_MB < MAX_MB)) || die "the image is $SIZE_MB MB; the limit is $MAX_MB MB."
(cd "$ROOT/build" && shasum -a 256 "$(basename "$DMG")" >"$(basename "$DMG").sha256")
echo "Packed $DMG ($SIZE_MB MB)"
cat "$DMG.sha256"
