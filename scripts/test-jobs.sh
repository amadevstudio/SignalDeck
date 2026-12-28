#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
printf '#!/bin/sh\nprintf "%%s\\n" "$*"\n' > "$tmp/ok"
printf '#!/bin/sh\necho device failure >&2\nexit 1\n' > "$tmp/fail"
printf '#!/bin/sh\nexec /bin/sleep 60\n' > "$tmp/hang"
printf '#!/bin/sh\ntrap "echo stopped > $0.stopped; exit 0" TERM\necho ready\nwhile :; do sleep 0.1; done\nexec /bin/sleep 60\n' > "$tmp/xdr"
printf '#!/bin/sh\necho ready\necho changed\nsleep 0.05\necho changed\nexec /bin/sleep 60\n' > "$tmp/watch"
mkdir "$tmp/first" "$tmp/second" "$tmp/quick"
cat > "$tmp/first/sd-audio" <<'EOF'
#!/bin/sh
[ "$1" = serve ] || exit 1
pid=$$
while IFS= read -r line; do
    printf '0\t%s\n%s' "${#pid}" "$pid"
done
EOF
cp "$tmp/first/sd-audio" "$tmp/second/sd-audio"
cat > "$tmp/quick/sd-audio" <<'EOF'
#!/bin/sh
[ "$1" = serve ] || exit 1
pid=$$
IFS= read -r line || exit 1
printf '0\t%s\n%s' "${#pid}" "$pid"
EOF
chmod +x "$tmp/"{ok,fail,hang,xdr,watch} "$tmp/"*/sd-audio
clang -std=gnu17 -Wall -Wextra -Werror platform/macos/jobs/job.c platform/macos/jobs/job_test.c -o "$tmp/job_test"
"$tmp/job_test" "$tmp/ok" "$tmp/fail" "$tmp/hang" "$tmp/xdr" "$tmp/watch" "$tmp/first/sd-audio" "$tmp/second/sd-audio" "$tmp/quick/sd-audio"
test -f "$tmp/xdr.stopped"
