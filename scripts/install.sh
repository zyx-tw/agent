#!/usr/bin/env bash
# Installs the agent for the current user on an Ubuntu host. Run it from a checkout after `swift build -c release
# --static-swift-stdlib`, or from an unpacked release with the binaries beside this script's folder.
#
#   scripts/install.sh            install or update, then start the services
#
# It installs Claude Code at the pinned version with the official installer, turns Claude Code's own updates off,
# and never touches a credential: you sign in yourself with `claude`.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bin="$HOME/.local/bin"
pin="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$here/Sources/AgentKit/Config.swift" 2>/dev/null || true)"
pin="${pin:-$(cat "$here/CLAUDE_VERSION" 2>/dev/null || true)}"
[ -n "$pin" ] || { echo "install: cannot find the pinned Claude Code version" >&2; exit 1; }

# The agent runs as a user of its own, never root: agentd refuses root, and a user that can become root.
[ "$(id -u)" -ne 0 ] || { echo "install: run this as the agent's own user, not root; see docs/safety.md" >&2; exit 1; }
root_group="$(id -nG | tr ' ' '\n' | grep -xE 'docker|lxd|incus-admin|libvirt|kvm-admin' | head -n1 || true)"
if sudo -n true 2>/dev/null || [ -n "$root_group" ]; then
  cat >&2 <<MSG
install: warning: this user can become root (${root_group:-sudo with no password}), so agentd will not start.
  Either run the agent as a user of its own (docs/safety.md, "Run the agent as its own user"),
  or set "permissions": { "privileged": true } in ~/.config/agent/config.json.
MSG
fi
memory_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
if [ "${memory_kb:-0}" -lt 15000000 ]; then
  echo "install: warning: this host has less than 16 GB of memory; each tab holds a Claude Code process" >&2
fi

for tool in tmux python3 gh curl; do
  command -v "$tool" >/dev/null || { echo "install: $tool is missing (sudo apt install $tool)" >&2; exit 1; }
done

find_binary() {
  for dir in "$here/.build/release" "$here/bin" "$here"; do
    [ -x "$dir/$1" ] && { echo "$dir/$1"; return; }
  done
  echo "install: $1 not found; build it with: swift build -c release --static-swift-stdlib" >&2
  exit 1
}

mkdir -p "$bin" "$HOME/.config/agent" "$HOME/.config/systemd/user"
install -m 0755 "$(find_binary agentd)" "$(find_binary agent-tab)" "$(find_binary agent-web)" "$bin/"
# The chat page's files, beside the binaries: agent-web finds them at ../share/agent/web.
mkdir -p "$HOME/.local/share/agent/web"
install -m 0644 "$here"/web/* "$HOME/.local/share/agent/web/"
install -m 0755 "$here/scripts/agent" "$here/scripts/agent-tasks" "$bin/"
install -m 0644 "$here/systemd/agent.service" "$here/systemd/agent-tasks.service" "$here/systemd/agent-web.service" \
  "$HOME/.config/systemd/user/"

# Claude Code at the version this release was tested with, by Anthropic's own installer.
if [ "$("$bin/claude" --version 2>/dev/null | cut -d' ' -f1)" != "$pin" ]; then
  curl -fsSL https://claude.ai/install.sh | bash -s "$pin"
fi
# Claude Code updates itself unless told not to: an update may change the screens agent-tab reads.
python3 - "$HOME/.claude/settings.json" <<'PY'
import json, os, sys
path = sys.argv[1]
os.makedirs(os.path.dirname(path), exist_ok=True)
try:
    settings = json.load(open(path))
except (OSError, ValueError):
    settings = {}
settings.setdefault("env", {})["DISABLE_AUTOUPDATER"] = "1"
json.dump(settings, open(path, "w"), indent=2)
PY

if [ ! -f "$HOME/.config/agent/config.json" ]; then
  install -m 0600 "$here/examples/minimal.json" "$HOME/.config/agent/config.json"
  echo "install: wrote ~/.config/agent/config.json from examples/minimal.json; edit the names in it"
fi

# The services run while you are logged out too.
loginctl enable-linger "$USER" 2>/dev/null || sudo loginctl enable-linger "$USER"
systemctl --user daemon-reload
systemctl --user enable --now agent.service agent-tasks.service agent-web.service
systemctl --user restart agent.service agent-web.service

cat <<MSG
install: done. Claude Code $pin is installed and does not update itself.
Next, if you have not yet: run \`cd <paths.projects, ~/src by default> && claude\` once, finish its setup,
sign in and trust that folder, then /exit. Every conversation starts there.
The daemon waits until then: journalctl --user -u agent -f
MSG
