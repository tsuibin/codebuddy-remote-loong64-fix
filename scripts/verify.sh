#!/bin/sh
# Local-side verification: resolver asset modes (issue #1) and, if running on
# a patched host, whether the arch functions accept loong64 (issue #3).
set -u

rc=0
P="$(npm root -g 2>/dev/null || true)/@tencent-ai/codebuddy-code"
echo "CodeBuddy Code prefix: $P"

for f in "$P" "$P/builtin/remote-host" \
         "$P/builtin/remote-host/runtime-resolve.sh" \
         "$P/builtin/remote-host/cbc-discovery-posix.sh" \
         "$P/builtin/remote-host/cbc-discovery-windows.ps1"; do
    [ -e "$f" ] || continue
    mode=$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f" 2>/dev/null || echo "????")
    dec=$((0$mode))
    if [ $((dec & 18)) -eq 0 ]; then
        echo "PASS  $mode  $f"
    else
        echo "FAIL  $mode  $f  (group/other writable)"
        rc=1
    fi
done

echo
echo "arch whitelist in discovered bundles:"
for d in "$P/dist" \
         "$HOME/.local/share/codebuddy/remote/releases/"*/lib/node_modules/@tencent-ai/codebuddy-code/dist \
         /usr/lib/node-*/lib/node_modules/@tencent-ai/codebuddy-code/dist; do
    [ -d "$d" ] || continue
    for f in "$d/codebuddy.js" "$d/codebuddy-headless.js"; do
        [ -f "$f" ] || continue
        if grep -q 'loong64' "$f"; then
            echo "PATCHED  $f"
        else
            echo "UNPATCHED  $f"
            rc=1
        fi
    done
done

exit "$rc"
