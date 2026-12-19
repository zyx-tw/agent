#!/usr/bin/env bash
# Checks that a Claude Code version still looks the way agent-tab and agentd read it, before any host runs it.
#
#   scripts/canary.sh            the pinned version (ClaudePin in Sources/AgentKit/Config.swift)
#   scripts/canary.sh latest     the newest release: CI runs this each day, so a change shows up first here
#
# It installs Claude Code with the official installer into a throwaway home folder, with no sign-in, and checks:
#   1. the command-line flags agent-tab passes;
#   2. the settings key and the environment variable the host depends on;
#   3. the keys of `claude auth status --json` the sign-in gate reads;
#   4. the first screen of a new install below its logo, against test/canary/first-screen.txt.
# A check without sign-in sees only what comes before it: the screens of a running conversation are covered by
# the tests with recorded screens in Tests/TabBridgeTests.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
pin="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$root/Sources/AgentKit/Config.swift")"
want="${1:-$pin}"
work="$(mktemp -d)"
server="canary-$$"
trap 'tmux -L "$server" kill-server 2>/dev/null || true; rm -rf -- "$work"' EXIT
export HOME="$work" DISABLE_AUTOUPDATER=1
failed=0
fail() { echo "FAIL: $*"; failed=1; }

curl -fsSL https://claude.ai/install.sh | bash -s "$want" >/dev/null
claude="$HOME/.local/bin/claude"
version="$("$claude" --version | cut -d' ' -f1)"
echo "claude $version (pinned $pin)"

help="$("$claude" --help)"
for flag in --session-id --resume --permission-mode --settings --model --mcp-config --append-system-prompt; do
  grep -q -- "$flag" <<<"$help" || fail "flag $flag is gone from claude --help"
done
binary="$(readlink -f "$claude")"
for word in append-system-prompt-file autoMemoryDirectory DISABLE_AUTOUPDATER PermissionRequest; do
  grep -aq -- "$word" "$binary" || fail "$word is gone from the binary"
done

status="$("$claude" auth status --json || true)"
python3 - "$status" <<'PY' || failed=1
import json, sys
said = json.loads(sys.argv[1])
for key in ("loggedIn",):
    if key not in said:
        print(f"FAIL: claude auth status --json has no {key}")
        sys.exit(1)
PY

tmux -L "$server" -f /dev/null new-session -d -x 120 -y 40 -c "$HOME" "$claude"
for _ in $(seq 1 30); do
  sleep 1
  screen="$(tmux -L "$server" capture-pane -p | sed 's/[[:space:]]*$//' | grep -v '^$' | sed -n "/Let's get started/,\$p" || true)"
  grep -q "Choose the text style" <<<"$screen" && break
done
expected="$root/test/canary/first-screen.txt"
if [ "${RECORD:-}" = 1 ]; then
  printf '%s\n' "$screen" >"$expected"
  echo "recorded $expected"
elif ! diff -u "$expected" <(printf '%s\n' "$screen"); then
  fail "the first screen changed"
fi

[ "$failed" = 0 ] && echo "ok: claude $version looks as agent-tab reads it"
exit "$failed"
