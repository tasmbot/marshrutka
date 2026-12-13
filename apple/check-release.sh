#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
zip=Marshrutka-0.5.0-macOS-arm64.zip
(cd dist && shasum -a 256 -c "$zip.sha256")
dest=$(mktemp -d /tmp/marshrutka-install.XXXXXX)
echo "$dest"
ditto -x -k "dist/$zip" "$dest"
app="$dest/Marshrutka.app"
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1 | grep Signature
spctl --assess --type execute --verbose=2 "$app" || echo "Gatekeeper did not approve this archive"
find "$app" -type f | sort
apple/.build/release-tools/venv/bin/python -B apple/Tools/check_payload.py "$app"
swiftc -parse-as-library -swift-version 5 -D STANDALONE -D PUBLIC_ZIP \
    -target arm64-apple-macosx14.0 $(find apple/Marshrutka/Core -name '*.swift' | sort) \
    apple/Tools/ReleaseProbe.swift -o "$dest/ReleaseProbe"
cd "$dest"
env -i HOME="$dest" PATH=/usr/bin:/bin LANG=en_US.UTF-8 ./ReleaseProbe "$app"
