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
if [[ "${1:-}" == --ui ]]; then
    mkdir -p build
    xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/menu_tests.m platform/macos/overlay/preferences.m platform/macos/overlay/panel_view.m platform/macos/overlay/menu.m -framework AppKit -framework QuartzCore -framework ServiceManagement -o build/menu_tests
    build/menu_tests
    /usr/bin/python3 platform/macos/audio/mixer_test.py
fi
