#!/bin/sh
# Patch CodeBuddy Code 2.187.0's arch whitelist for loong64 / loongarch64.
#
# Must run on the REMOTE host as the user that owns the CodeBuddy installs.
# Idempotent: already-patched files are left alone. Originals are backed up
# once with a .arch-backup suffix.
set -eu

DIRS=""
add_dir() { [ -d "$1" ] && DIRS="$DIRS $1"; return 0; }

# Gateway-style install prefix (~/.local/share/codebuddy/remote/releases/<ver>/...)
for d in "$HOME"/.local/share/codebuddy/remote/releases/*/lib/node_modules/@tencent-ai/codebuddy-code/dist; do
    add_dir "$d"
done
# Distro Node install (/usr/lib/node-<ver>/lib/node_modules/...)
for d in /usr/lib/node-*/lib/node_modules/@tencent-ai/codebuddy-code/dist; do
    add_dir "$d"
done
# Optional: global npm install on this host
if command -v npm >/dev/null 2>&1; then
    add_dir "$(npm root -g 2>/dev/null || true)/@tencent-ai/codebuddy-code/dist"
fi

if [ -z "$DIRS" ]; then
    echo "No CodeBuddy Code dist/ directory found." >&2
    exit 1
fi

python3 - "$DIRS" <<'PY'
import os, sys

dirs = [d for d in sys.argv[1].split() if d]
NEW = 'if("loong64"===eA||"loongarch64"===eA)return"x64";'
PAIRS = [
    # (original upstream form, patched form)
    ('function archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;return}',
     'function archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;' + NEW + 'return}'),
    ('function remote_host_ensure_command_strategy_archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;return}',
     'function remote_host_ensure_command_strategy_archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;' + NEW + 'return}'),
    # partially patched form (loongarch64 only) — add loong64
    ('function archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;if("loongarch64"===eA)return"x64";return}',
     'function archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;' + NEW + 'return}'),
    ('function remote_host_ensure_command_strategy_archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;if("loongarch64"===eA)return"x64";return}',
     'function remote_host_ensure_command_strategy_archFromNode(eA){if("x64"===eA||"arm64"===eA)return eA;' + NEW + 'return}'),
]

changed = 0
for d in dirs:
    for name in ("codebuddy.js", "codebuddy-headless.js"):
        p = os.path.join(d, name)
        if not os.path.isfile(p):
            continue
        s = open(p, encoding="utf8", errors="replace").read()
        orig = s
        for old, new in PAIRS:
            s = s.replace(old, new)
        if s == orig:
            print("SKIP (already patched / pattern absent)", p)
            continue
        bak = p + ".arch-backup"
        if not os.path.exists(bak):
            open(bak, "w", encoding="utf8").write(orig)
        open(p, "w", encoding="utf8").write(s)
        print("PATCHED", p)
        changed += 1

print("Patched %d file(s)." % changed)
PY
