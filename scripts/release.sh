#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" app/Info.plist)"
out="$PWD/build/release"
stage="$out/dmg-stage"
app="$PWD/build/SignalDeck.app"

./build.sh

rm -rf "$out"
mkdir -p "$stage"
cp -R "$app" "$stage/SignalDeck.app"
ln -s /Applications "$stage/Applications"

dmg="$out/SignalDeck-${version}-arm64.dmg"
zip="$out/SignalDeck-${version}-arm64.zip"

hdiutil create -volname "SignalDeck ${version}" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
rm -rf "$stage"

ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

(
    cd "$out"
    shasum -a 256 "$(basename "$dmg")" "$(basename "$zip")" > SHA256SUMS.txt
)

ls -lh "$dmg" "$zip" "$out/SHA256SUMS.txt"
cat "$out/SHA256SUMS.txt"
