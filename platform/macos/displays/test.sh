#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
xcrun clang -O2 -Wall -Wextra -Werror "$root/protocol.c" "$root/protocol_tests.c" -o "$scratch/protocol-tests"
"$scratch/protocol-tests"
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -DSD_TEST \
    "$root/main.c" "$root/protocol.c" "$root/driver.m" "$root/xdr.m" \
    -framework AppKit -framework CoreGraphics -framework IOKit -framework Metal -framework QuartzCore -o "$scratch/sd-displays"
"$scratch/sd-displays" _test_timeout
echo "PASS: hung worker deadline"
expect_invalid() {
    rc=0
    "$scratch/sd-displays" "$@" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 2 ]; then
        printf 'Expected usage error for %s; status %s\n' "$*" "$rc" >&2
        exit 1
    fi
}
expect_invalid
expect_invalid list extra
expect_invalid set 0 50
expect_invalid set -1 50
expect_invalid set 4294967296 50
expect_invalid set 1 -1
expect_invalid set 1 101
expect_invalid set 1 50foo
expect_invalid set 1
expect_invalid xdr-run 1 0 $$
expect_invalid xdr-run 1 26 $$
expect_invalid xdr-run 1 25 0
expect_invalid xdr-run 1 25 1
expect_invalid xdr-run 1 25
echo "PASS: 14 invalid CLI calls, no hardware writes"
# Safe read-only smoke. Terminal without a WindowServer connection may have
# zero displays, so only validate the records returned.
for mode in list list-native; do
    "$scratch/sd-displays" "$mode" | awk -F '\t' '
NF != 4 || $1 !~ /^[0-9]+$/ || $2 == "" ||
$3 !~ /^(-1|[0-9]+)$/ || $3 < -1 || $3 > 100 ||
($4 != "0" && $4 != "1") || ($4 == "0" && $3 != -1) ||
($4 == "1" && $3 < 0) { bad=1 }
END { exit bad }'
done
echo "PASS: read-only list format"

"$scratch/sd-displays" xdr-list | awk -F '\t' '
NF != 4 || $1 !~ /^[0-9]+$/ || $2 < 1 || $3 < 1 || ($4 != "0") { bad=1 }
END { exit bad }'
echo "PASS: read-only XDR probe never advertises activation"
# A valid direct invocation must fail without creating any window.
rc=0
"$scratch/sd-displays" xdr-run 1 15 $$ 2>"$scratch/xdr-error" || rc=$?
test "$rc" = 1
grep -q "XDR boost disabled" "$scratch/xdr-error"
echo "PASS: direct XDR activation fails closed"
# Regression test: boost is 1..25 (percent above SDR), never 100..160.
rc=0
SD_XDR_EXPERIMENTAL=1 "$scratch/sd-displays" xdr-run 1 115 $$ 2>"$scratch/xdr-range" || rc=$?
test "$rc" = 2
echo "PASS: XDR boost range rejects 115 (expects 1..25 percent above SDR)"

/usr/bin/python3 - "$scratch/sd-displays" <<'EOF'
import os, subprocess, sys
exe = sys.argv[1]
p = subprocess.Popen([exe, "serve", str(os.getpid())],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    p.stdin.write(b"bogus\n")
    p.stdin.flush()
    hdr = p.stdout.readline().decode()
    rc, length = map(int, hdr.strip().split("\t"))
    body = p.stdout.read(length)
    assert rc == 2 and len(body) == length
    p.stdin.write(b"_probe-native 999999\n")
    p.stdin.flush()
    hdr2 = p.stdout.readline().decode()
    rc2, length2 = map(int, hdr2.strip().split("\t"))
    body2 = p.stdout.read(length2)
    assert rc2 == 1 and len(body2) == length2
finally:
    p.stdin.close()
    assert p.wait(timeout=3) == 0
print("PASS: warm native display worker protocol")

p2 = subprocess.Popen([exe, "serve-ddc", "999999", str(os.getpid())],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    p2.stdin.write(b"_drag 1 50\n")
    p2.stdin.flush()
    hdr = p2.stdout.readline().decode()
    rc, length = map(int, hdr.strip().split("\t"))
    body = p2.stdout.read(length)
    assert rc == 2 and len(body) == length
    p2.stdin.write(b"_probe 999999\n")
    p2.stdin.flush()
    hdr2 = p2.stdout.readline().decode()
    rc2, length2 = map(int, hdr2.strip().split("\t"))
    body2 = p2.stdout.read(length2)
    assert rc2 == 1 and len(body2) == length2
finally:
    p2.stdin.close()
    assert p2.wait(timeout=3) == 0
print("PASS: warm per-display DDC worker protocol")
EOF
