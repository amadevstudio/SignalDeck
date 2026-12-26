#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${1:-"$root/sd-displays"}
# The driver uses Apple's runtime-resolved SPI. No dependency or privilege
# beyond the current user session is installed.
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
    "$root/main.c" "$root/protocol.c" "$root/driver.m" "$root/xdr.m" \
    -framework AppKit -framework CoreGraphics -framework IOKit -framework Metal -framework QuartzCore -o "$out"
