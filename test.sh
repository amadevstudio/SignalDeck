#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./setup-toolchain.sh
./scripts/blood.sh test
./scripts/blood.sh check
./scripts/blood.sh lint
/usr/bin/python3 scripts/check-contracts.py --self-test
/usr/bin/python3 scripts/check-contracts.py
./scripts/test-jobs.sh
./platform/macos/audio/test.sh
./platform/macos/displays/test.sh
./platform/macos/audio/test-tap.sh
mkdir -p build
xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/release_tests.m -framework Foundation -o build/release_tests
./build/release_tests
xcrun clang -Wall -Werror -O2 platform/macos/telemetry/telemetry.c platform/macos/telemetry/telemetry_tests.c -framework CoreFoundation -framework IOKit -o build/telemetry_tests
./build/telemetry_tests
xcrun clang -Wall -Werror -O2 platform/macos/telemetry/network.c platform/macos/telemetry/disks.c platform/macos/telemetry/ports.c platform/macos/telemetry/stage2_tests.c -framework CoreFoundation -framework IOKit -framework SystemConfiguration -framework DiskArbitration -o build/stage2_tests
./build/stage2_tests
xcrun clang -Wall -Werror -O2 platform/macos/telemetry/cycle_tests.c -framework CoreFoundation -framework IOKit -framework DiskArbitration -o build/cycle_tests
./build/cycle_tests
xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/quota.m platform/macos/overlay/cache_tests.m -framework Foundation -o build/cache_tests
./build/cache_tests
if [[ "${1:-}" == --live-updates ]]; then
    xcrun clang -Wall -Werror -O2 platform/macos/telemetry/{live_cycle_tests,disks,network}.c -framework CoreFoundation -framework SystemConfiguration -framework IOKit -framework DiskArbitration -o build/live_cycle_tests
    ./build/live_cycle_tests --reopen
    ./build/live_cycle_tests --slow
fi
xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/quota.m platform/macos/overlay/quota_client.m platform/macos/overlay/quota_cache.m platform/macos/overlay/quota_tests.m -framework Foundation -o build/quota_tests
./build/quota_tests
xcrun clang -Wall -Werror -fobjc-arc platform/macos/overlay/quota.m platform/macos/overlay/quota_protocol_tests.m -framework Foundation -o build/quota_protocol_tests
./build/quota_protocol_tests
/usr/bin/python3 scripts/test-statusline.py
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{quota,statusline}.m -framework Foundation -o build/sd-statusline
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{quota,quota_cache,statusline_tests}.m -framework Foundation -o build/statusline_tests
./build/statusline_tests
/usr/bin/python3 scripts/check-folder-contracts.py
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folders,folders_tests}.m -framework Foundation -o build/folders_tests
./build/folders_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folder_rules,folder_rules_tests}.m -framework Foundation -o build/folder_rules_tests
./build/folder_rules_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folder_rules,folder_dock_drag,folder_dock_drag_tests}.m -framework Foundation -o build/folder_dock_drag_tests
./build/folder_dock_drag_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folders,folder_cmd_drag,folder_cmd_drag_tests}.m -framework Foundation -o build/folder_cmd_drag_tests
./build/folder_cmd_drag_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folder_process_ledger,folder_process_ledger_tests}.m -framework Foundation -o build/folder_process_ledger_tests
./build/folder_process_ledger_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folder_live_icons,folder_live_icons_tests}.m -framework AppKit -o build/folder_live_icons_tests
./build/folder_live_icons_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{menubar_capture,menubar_native,menubar_hider,menubar_service_menu,menubar_tests}.m -framework AppKit -framework ScreenCaptureKit -framework ApplicationServices -o build/menubar_tests
./build/menubar_tests
xcrun clang -O2 -Wall -Werror -fobjc-arc platform/macos/overlay/{folders,dock_folder_helper,dock_folder_tests}.m -framework AppKit -framework ApplicationServices -framework CoreServices -framework ImageIO -framework UniformTypeIdentifiers -o build/dock_folder_tests
./build/dock_folder_tests
compile_suite() {
    local suite="$1"
    local flags=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && flags+=("$line")
    done < <(/usr/bin/python3 scripts/check-contracts.py --ui-flags)
    xcrun clang -O2 -Wall -Werror -fobjc-arc "platform/macos/overlay/$suite.m" "${flags[@]}" -o "build/$suite"
}
if [[ "${1:-}" == --live-quotas ]]; then
    compile_suite live_quota_tests
    build/live_quota_tests
fi
if [[ "${1:-}" == --ui || "${1:-}" == --stress ]]; then
    compile_suite dashboard_stress
    build/dashboard_stress
    if [[ "$1" == --stress ]]; then build/dashboard_stress --stress; fi
fi
if [[ "${1:-}" == --ui || "${1:-}" == --stress || "${1:-}" == --live-updates ]]; then
    suite=menu_tests
    if [[ "$1" == --stress ]]; then suite=menu_stress; fi
    if [[ "$1" == --live-updates ]]; then suite=updates_ui_tests; fi
    compile_suite "$suite"
    if [[ "$suite" == menu_tests ]]; then "build/$suite" --folders; "build/$suite" --login; fi
    "build/$suite"
    /usr/bin/python3 platform/macos/audio/mixer_test.py
fi
