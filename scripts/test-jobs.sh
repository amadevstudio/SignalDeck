#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
printf '#!/bin/sh\nprintf "%%s\\n" "$*"\n' > "$tmp/ok"
printf '#!/bin/sh\necho device failure >&2\nexit 1\n' > "$tmp/fail"
printf '#!/bin/sh\nexec /bin/sleep 60\n' > "$tmp/hang"
printf '#!/bin/sh\n[ "$SD_XDR_EXPERIMENTAL" = 1 ] || exit 1\ntrap "echo stopped > $0.stopped; exit 0" TERM\necho ready\nwhile :; do sleep 0.1; done\nexec /bin/sleep 60\n' > "$tmp/xdr"
printf '#!/bin/sh\necho ready\necho changed\nsleep 0.05\necho changed\nexec /bin/sleep 60\n' > "$tmp/watch"
chmod +x "$tmp/"{ok,fail,hang,xdr,watch}
clang -std=gnu17 -Wall -Wextra -Werror platform/macos/jobs/job.c platform/macos/jobs/job_test.c -o "$tmp/job_test"
"$tmp/job_test" "$tmp/ok" "$tmp/fail" "$tmp/hang" "$tmp/xdr" "$tmp/watch"
test -f "$tmp/xdr.stopped"
