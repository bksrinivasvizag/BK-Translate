#!/bin/bash
# Builds bktranslation.app (Apple Silicon + Intel) and bktranslation.dmg.
# Needs: macOS 13+ with the Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
OUT=build
APP="$OUT/bktranslation.app"
mkdir -p "$OUT"

echo "== compiling"
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" -o "$OUT/bktranslation-$arch" src/*.swift
done
lipo -create -output "$OUT/bktranslation" "$OUT/bktranslation-arm64" "$OUT/bktranslation-x86_64"

echo "== icon"
if [ ! -f "$OUT/AppIcon.icns" ]; then
    rm -rf "$OUT/AppIcon.iconset"
    swift make-icon.swift "$OUT/AppIcon.iconset"
    iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
fi

echo "== app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/bktranslation" "$APP/Contents/MacOS/bktranslation"
cp Info.plist "$APP/Contents/Info.plist"
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - "$APP"          # ad-hoc signature (no Apple Developer ID)
codesign --verify --verbose=1 "$APP"

echo "== dmg"
STAGE="$OUT/dmg"
rm -rf "$STAGE" "$OUT/bktranslation.dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
[ -f README-mac.txt ] && cp README-mac.txt "$STAGE/README.txt"
hdiutil create -quiet -volname bktranslation -srcfolder "$STAGE" -ov -format UDZO "$OUT/bktranslation.dmg"
ls -lh "$OUT/bktranslation.dmg" "$APP/Contents/MacOS/bktranslation"
lipo -info "$APP/Contents/MacOS/bktranslation"

echo "== portable app archive"
PORTABLE="$OUT/portable"
rm -rf "$PORTABLE" "$OUT/BK-Translate-macOS-Portable.zip"
mkdir -p "$PORTABLE"
ditto "$APP" "$PORTABLE/bktranslation.app"
cp README-mac.txt "$PORTABLE/README.txt"
ditto -c -k --sequesterRsrc "$PORTABLE" "$OUT/BK-Translate-macOS-Portable.zip"
