#!/bin/sh
set -eu
cd "$(dirname "$0")"
./build-tap.sh
xcrun clang -O2 -Wall -Wextra -Werror tap_tests.c tap_logic.c -o .build/tap_tests
.build/tap_tests
expect_usage() {
    code=0
    .build/sd-audio-tap "$@" >/dev/null 2>&1 || code=$?
    [ "$code" -eq 2 ] || { printf 'Expected usage error (%s): %s\n' "$code" "$*" >&2; exit 1; }
}
expect_usage
expect_usage 123 50
expect_usage --experimental 0 0
expect_usage --experimental 1 50
expect_usage --experimental 99999999999 10
expect_usage --experimental 123 100
expect_usage --experimental 123 -1
expect_usage --experimental 123 50 extra
printf 'Experimental tap CLI validation tests passed (no actual tap created)\n'
