#!/bin/bash
# GitHub artifact. Never read any app state, network responses, developer DB or private seed.
set -euo pipefail
cd "$(dirname "$0")/.."
VER=0.5.0
CAT="catalog/Moscow.json"
[[ -s "$CAT" ]] || { echo "Подготовьте каталог по docs/apple/RELEASE.md"; exit 1; }
mkdir -p dist apple/.build
stage=$(mktemp -d "$PWD/apple/.build/desktop.XXXXXX")
APP="$stage/Marshrutka.app"
ZIP="$PWD/dist/Marshrutka-$VER-macOS-arm64.zip"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$stage/Icon.iconset"
mkdir -p "$APP/Contents/Helpers"
./apple/pack-server.sh
cp apple/.build/release-tools/MarshrutkaAPI "$APP/Contents/Helpers/"
apple/.build/release-tools/venv/bin/python apple/Tools/notices.py "$APP/Contents/Resources/ThirdParty.txt"
swiftc -parse-as-library -swift-version 5 -D STANDALONE -D PUBLIC_ZIP -O -whole-module-optimization \
    -target arm64-apple-macosx14.0 -module-name MarshrutkaDesktop \
    $(find apple/Marshrutka -name '*.swift' | sort) -o "$APP/Contents/MacOS/MarshrutkaDesktop"
src="apple/Marshrutka/Resources/Assets.xcassets/AppIcon.appiconset"
for n in 16 32 128 256 512; do
    cp "$src/Mark-$n.png" "$stage/Icon.iconset/icon_${n}x${n}.png"
    cp "$src/Mark-$((n*2)).png" "$stage/Icon.iconset/icon_${n}x${n}@2x.png"
done
iconutil -c icns "$stage/Icon.iconset" -o "$APP/Contents/Resources/Marshrutka.icns"
cp "$CAT" "$APP/Contents/Resources/Moscow.json"
cp catalog/Data-LICENSE.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MarshrutkaDesktop</string>
<key>CFBundleIdentifier</key><string>local.marshrutka.desktop</string>
<key>CFBundleName</key><string>Marshrutka</string>
<key>CFBundleIconFile</key><string>Marshrutka.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>5</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHumanReadableCopyright</key><string>Каталог © Участники OpenStreetMap · ODbL 1.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --norsrc --keepParent "$APP" "$stage/archive.zip"
mv "$stage/archive.zip" "$ZIP"
shasum -a 256 "$ZIP" > "$stage/checksum.txt"
(cd dist && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
cat "$stage/checksum.txt"
