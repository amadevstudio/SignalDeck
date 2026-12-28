#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

/usr/bin/python3 scripts/check-contracts.py
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" app/Info.plist)"
out="$PWD/build/release"
stage="$out/dmg-stage"
app="$PWD/build/SignalDeck.app"

# Default public release artifacts to ad-hoc signing instead of a local dev cert.
export SD_CODESIGN_ID="${SD_CODESIGN_ID:--}"
./build.sh
codesign --verify --deep --strict "$app"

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
    shasum -a 256 -c SHA256SUMS.txt
)

ls -lh "$dmg" "$zip" "$out/SHA256SUMS.txt"
cat "$out/SHA256SUMS.txt"
