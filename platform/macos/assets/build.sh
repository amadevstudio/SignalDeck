#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:?usage: build.sh <app-resources-dir>}"
mkdir -p .build "$out"
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc gen-icon.m -framework AppKit -framework CoreGraphics -o .build/gen-icon
rm -rf .build/Assets.xcassets
.build/gen-icon .build/Assets.xcassets
xcrun actool .build/Assets.xcassets \
    --compile "$out" \
    --platform macosx \
    --minimum-deployment-target 15.0 \
    --app-icon AppIcon \
    --output-partial-info-plist .build/icon-info.plist \
    >/dev/null
