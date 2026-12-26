#!/bin/sh
set -eu
cd "$(dirname "$0")"
./build.sh
xcrun clang -O2 -Wall -Wextra -Werror logic_tests.c audio_logic.c -o .build/logic_tests
.build/logic_tests
# Input validation occurs before touching HAL; never send a real write in tests.
expect_usage() {
    code=0
    .build/sd-audio "$@" >/dev/null 2>&1 || code=$?
    [ "$code" -eq 2 ] || { printf 'Expected usage error (%s): %s\n' "$code" "$*" >&2; exit 1; }
}
expect_usage
expect_usage list extra
expect_usage apps extra
expect_usage set
expect_usage set nope 25
expect_usage set 0 25
expect_usage set 5 -1
expect_usage set 5 101
expect_usage set 4294967296 0
expect_usage select +1
expect_usage select 1 extra
expect_usage select 0
printf 'Audio CLI validation tests passed\n'
# Read-only live checks optional because the automation sandbox may deny HAL.
if [ "${1:-}" = --live ]; then
    outputs=$(.build/sd-audio list)
    clients=$(.build/sd-audio apps)
    printf '%s\n' "$outputs" | awk -F '\t' 'NF == 0 { next } NF != 5 || $1 !~ /^[0-9]+$/ || $3 < -1 || $3 > 100 || $4 !~ /^[01]$/ || $5 !~ /^[01]$/ { exit 1 }'
    printf '%s\n' "$clients" | awk -F '\t' 'NF == 0 { next } NF != 4 || $1 !~ /^[0-9]+$/ || $3 != -1 || $4 !~ /^[01]$/ { exit 1 }'
    printf 'Read-only live audio protocol passed\n'
fi
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc identity_tests.m -framework AppKit -o .build/identity_tests
.build/identity_tests
/usr/bin/python3 - <<'EOF'
import os, subprocess
p = subprocess.Popen([".build/sd-audio", "serve", str(os.getpid())],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    p.stdin.write(b"list\n")
    p.stdin.flush()
    hdr = p.stdout.readline().decode()
    rc, length = map(int, hdr.strip().split("\t"))
    body = p.stdout.read(length)
    assert rc == 0 and len(body) == length
    p.stdin.write(b"bogus\n")
    p.stdin.flush()
    hdr2 = p.stdout.readline().decode()
    rc2, length2 = map(int, hdr2.strip().split("\t"))
    body2 = p.stdout.read(length2)
    assert rc2 == 2 and len(body2) == length2
finally:
    p.stdin.close()
    assert p.wait(timeout=3) == 0
print("Warm audio worker protocol passed")

w = subprocess.Popen([".build/sd-audio", "watch", str(os.getpid())],
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    line = w.stdout.readline().decode().strip()
    assert line == "ready", line
finally:
    w.terminate()
    w.wait(timeout=3)
print("Audio CoreAudio watcher startup passed")
EOF
