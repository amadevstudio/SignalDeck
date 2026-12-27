#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./setup-toolchain.sh
./scripts/blood.sh test
./scripts/blood.sh check
./scripts/blood.sh lint
./scripts/test-jobs.sh
./platform/macos/audio/test.sh
./platform/macos/displays/test.sh
./platform/macos/audio/test-tap.sh
mkdir -p build
xcrun clang -Wall -Werror -O2 platform/macos/telemetry/telemetry.c platform/macos/telemetry/telemetry_tests.c -framework CoreFoundation -framework IOKit -o build/telemetry_tests
./build/telemetry_tests
xcrun clang -Wall -Werror -O2 platform/macos/telemetry/network.c platform/macos/telemetry/disks.c platform/macos/telemetry/ports.c platform/macos/telemetry/stage2_tests.c -framework CoreFoundation -framework IOKit -framework SystemConfiguration -framework DiskArbitration -o build/stage2_tests
./build/stage2_tests
xcrun clang -Wall -Werror -fobjc-arc platform/macos/p2/p2_modules.m platform/macos/p2/p2_tests.m -framework Foundation -o build/p2_tests
./build/p2_tests
xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/quota.m platform/macos/overlay/quota_client.m platform/macos/overlay/quota_tests.m -framework Foundation -o build/quota_tests
./build/quota_tests
if [[ "${1:-}" == --ui || "${1:-}" == --stress ]]; then
    suite=menu_tests
    if [[ "$1" == --stress ]]; then suite=menu_stress; fi
    xcrun clang -O2 -Wall -Werror -fobjc-arc "platform/macos/overlay/$suite.m" platform/macos/audio/hotkey.c platform/macos/overlay/controls.m platform/macos/overlay/camera.m platform/macos/overlay/dock_preview.m platform/macos/overlay/profiles.m platform/macos/overlay/quota.m platform/macos/overlay/quota_client.m platform/macos/overlay/permissions.m platform/macos/overlay/preferences.m platform/macos/overlay/panel_rows.m platform/macos/overlay/panel_view.m platform/macos/overlay/menu.m -framework AppKit -framework CoreAudio -framework AVFoundation -framework QuartzCore -framework ServiceManagement -framework ApplicationServices -framework CoreGraphics -framework Carbon -framework ScreenCaptureKit -o "build/$suite"
    "build/$suite"
    /usr/bin/python3 platform/macos/audio/mixer_test.py
fi
