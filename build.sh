#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dev=0
if [[ "${1:-}" == --dev ]]; then dev=1; fi
./setup-toolchain.sh
mkdir -p build/SignalDeck.app/Contents/MacOS build/SignalDeck.app/Contents/Resources
root="$PWD"
bin="$root/build/SignalDeck.app/Contents/MacOS"
res="$root/build/SignalDeck.app/Contents/Resources"
cp app/Info.plist build/SignalDeck.app/Contents/Info.plist
if [[ "$dev" -eq 1 ]]; then
    /usr/libexec/PlistBuddy -c "Add :LSEnvironment dict" -c "Add :LSEnvironment:SD_LOG string 1" build/SignalDeck.app/Contents/Info.plist
fi
./platform/macos/assets/build.sh "$res"
./platform/macos/displays/build.sh "$bin/sd-displays"
./platform/macos/audio/build.sh "$bin"
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{quota,statusline}.m -framework Foundation -o "$bin/sd-statusline"
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/folder_helper_main.m -framework AppKit -framework ApplicationServices -o "$bin/sd-folder-helper"
if [[ "$dev" -eq 1 ]]; then
    ./scripts/blood.sh build --dev -o "$bin/SignalDeck"
else
    ./scripts/blood.sh build --release -o "$bin/SignalDeck"
    for exe in "$bin/"{SignalDeck,sd-statusline,sd-folder-helper,sd-displays,sd-audio,sd-audio-tap}; do strip -x "$exe"; done
fi
sign_id="${SD_CODESIGN_ID:-}"
if [[ -z "$sign_id" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"SignalDeck Dev"'; then
        sign_id="SignalDeck Dev"
    else
        sign_id="-"
    fi
fi
for exe in "$bin/"{SignalDeck,sd-statusline,sd-folder-helper,sd-displays,sd-audio,sd-audio-tap}; do codesign --force --sign "$sign_id" "$exe"; done
codesign --force --sign "$sign_id" build/SignalDeck.app
codesign --verify --deep --strict build/SignalDeck.app
if [[ "$dev" -eq 1 ]]; then
    echo "Built (dev, logs -> ~/Library/Logs/SignalDeck/dev.log): $root/build/SignalDeck.app"
else
    echo "Built: $root/build/SignalDeck.app"
fi
