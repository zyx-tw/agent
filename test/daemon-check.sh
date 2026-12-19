#!/usr/bin/env bash
# Checks agentd end to end, with a stand-in for Claude Code (test/fake-claude): a daemon of its own, run as a user
# service with its cgroup delegated as agent.service runs it, on its own socket, state, home folder and config.
#
#   test/daemon-check.sh [folder with agentd and agent-tab]     default: .build/release
#
# It opens a tab, sends it a message, has its Claude Code ask for a permission in the default mode, checks that a
# program on this host cannot answer it and the person can, checks that the gate refuses a credential read and holds a
# delete until the person says no, closes the tab, and checks that no process is left. The config sets
# permissions.privileged: a CI runner's user can run sudo with no password. It
# also checks what every conversation starts with: the classic renderer named in its settings (a new install
# otherwise stops at a menu that offers the fullscreen one), and the folder `paths.projects` (Claude Code trusts the
# home folder for one session only).
#
# It needs a user manager (`systemctl --user`), tmux and python3. Set AGENT_CHECK_KEEP=1 to keep the work folder.
set -euo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
root="$(cd "$(dirname "$0")/.." && pwd)"
bin="$(realpath "${1:-$root/.build/release}")"
for program in agentd agent-tab; do
  [ -x "$bin/$program" ] || { echo "FAIL: no $bin/$program; build with swift build -c release"; exit 1; }
done
pin="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$root/Sources/AgentKit/Config.swift")"
work="$(mktemp -d)"
# agentd takes its cgroup only in a unit whose name starts with agent and ends in .service.
unit="agent-check-$$.service"
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  # A stopped agentd leaves its tabs running (KillMode=process): this check's go with it.
  pkill -9 -f "$work" 2>/dev/null || true
  if [ -n "${AGENT_CHECK_KEEP:-}" ]; then echo "kept $work"; else rm -rf -- "$work"; fi
}
trap cleanup EXIT

mkdir -m 700 "$work/run" "$work/state"
mkdir -p "$work/bin" "$work/home" "$work/projects" "$work/memory"
cp "$root/test/fake-claude" "$work/bin/claude"
chmod +x "$work/bin/claude"
cat >"$work/config.json" <<JSON
{
  "version": 1,
  "name": "Mochi",
  "owner": { "name": "Alex" },
  "permissions": { "mode": "default", "privileged": true },
  "paths": { "state": "$work/state", "memory": "$work/memory", "projects": "$work/projects", "socket": "$work/run/agent.sock" }
}
JSON
# What Claude Code keeps once it is set up and trusts the folder: the sign-in gate reads it.
cat >"$work/home/.claude.json" <<JSON
{ "hasCompletedOnboarding": true, "projects": { "$work/projects": { "hasTrustDialogAccepted": true } } }
JSON
echo "how the home conversation speaks" >"$work/voice.md"

export AGENT_SOCKET="$work/run/agent.sock" CHECK_WORK="$work" CHECK_LOG="$work/agentd.log"
# The person is a process of this name (the check's own client below); any other process is a program.
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes -p KillMode=process \
  -p StandardOutput="append:$work/agentd.log" -p StandardError="append:$work/agentd.log" \
  -E HOME="$work/home" -E PATH="$work/bin:/usr/local/bin:/usr/bin:/bin" -E AGENT_CONFIG="$work/config.json" \
  -E AGENT_SOCKET="$AGENT_SOCKET" -E AGENT_PERSON_NAME=check-person -E AGENT_CLAUDE="$work/bin/claude" -E AGENT_MCP= \
  -E AGENT_CLAUDE_HOME="$work/home/.claude" -E AGENT_HOME_VOICE="$work/voice.md" -E FAKE_CLAUDE_VERSION="$pin" \
  "$bin/agentd"
for _ in $(seq 100); do [ -S "$AGENT_SOCKET" ] && break; sleep 0.1; done
[ -S "$AGENT_SOCKET" ] || { echo "FAIL: agentd did not listen"; cat "$work/agentd.log"; exit 1; }
grep -q "cgroup: each session runs in a group of its own" "$work/agentd.log" \
  && echo "ok   agentd takes its delegated cgroup" || { echo "FAIL: agentd did not take its cgroup"; cat "$work/agentd.log"; exit 1; }
grep -q "claude: $pin, the pinned version" "$work/agentd.log" \
  && echo "ok   agentd finds the pinned Claude Code" || { echo "FAIL: agentd did not find the stand-in as the pinned version"; exit 1; }
if AGENT_CONFIG="$work/config.json" "$bin/agentd" 2>/dev/null; then echo "FAIL: a second agentd ran"; exit 1; fi
echo "ok   a second agentd on the same socket leaves at once"

python3 -I - <<'PY' || { echo "--- agentd log"; tail -40 "$CHECK_LOG"; exit 1; }
import ctypes, json, os, socket, subprocess, sys, threading, time

# The person, as agentd sees it: a process of the name AGENT_PERSON_NAME gives.
ctypes.CDLL(None).prctl(15, b"check-person", 0, 0, 0)
path, work, log = os.environ["AGENT_SOCKET"], os.environ["CHECK_WORK"], os.environ["CHECK_LOG"]

def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok: sys.exit(1)
def until(test, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return True
        time.sleep(0.2)
    return False
def lines(name):
    try: return [json.loads(l) for l in open(os.path.join(work, "bin", name))]
    except FileNotFoundError: return []
def left():
    # Every process of this check's tabs: agent-tab, its tmux, the stand-in and its children name the work folder.
    found = []
    for p in filter(str.isdigit, os.listdir("/proc")):
        try: args = open(f"/proc/{p}/cmdline", "rb").read()
        except OSError: continue
        if work.encode() in args: found.append(args.replace(b"\0", b" ").decode(errors="replace").strip())
    return found

# The gate opens once agentd has read the sign-in: until then a create hears why it waits.
created = {}
check("agentd opens a tab once Claude Code is signed in", until(lambda: created.update(once({"create": True})) or "id" in created))
tab = created["id"]
heard = []
watch = connect({"watch": True})
threading.Thread(target=lambda: [heard.append(json.loads(l)) for l in watch.makefile()], daemon=True).start()
def shown(): return next((t for t in (heard[-1]["tabs"] if heard else []) if t["id"] == tab), {})
check("a watcher hears the new tab", until(lambda: shown() != {}, 5))

follow = connect({"attach": tab}); stream = follow.makefile()
first = json.loads(stream.readline())
check("the person follows the tab", first.get("type") == "agent_attached")
events = []
threading.Thread(target=lambda: [events.append(json.loads(l)) for l in stream], daemon=True).start()
def said(): return [b.get("text") for e in events if e.get("type") == "assistant" for b in e["message"]["content"] if b.get("type") == "text"]
def say(words): follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": words}}) + "\n").encode())

say("hello there")
check("a message is answered", until(lambda: "All done." in said()))
check("and the tab goes idle", until(lambda: shown().get("status") == "Idle", 10))

starts = lines("starts")
check("Claude Code started once", len(starts) == 1)
check("in the folder paths.projects names, not the home folder", starts[0]["cwd"] == os.path.join(work, "projects"))
check("with the classic renderer named, so no menu offers the fullscreen one", starts[0]["settings"].get("tui") == "default")
argv = starts[0]["argv"]
check("in the permission mode of the config", argv[argv.index("--permission-mode") + 1] == "default")
allowed = starts[0]["settings"].get("permissions", {}).get("allow", [])
check("a work tab may close its task but not open tabs without asking",
      "mcp__agent__task_done" in allowed and "mcp__agent" not in allowed and "mcp__agent__tab_open" not in allowed)
gate = [h for h in starts[0]["settings"]["hooks"]["PreToolUse"] if h.get("matcher") == "*"]
check("with the gate before every tool, closed when it fails", gate and gate[0]["hooks"][0].get("onFailure") == "block")

say("need permission to run a command")
asked = []
check("a permission request waits for the person", until(lambda: shown().get("status", "").startswith("Needs"), 15))
check("and reaches the person's client", until(lambda: asked.extend(e for e in events if e.get("type") == "control_request"
      and e["request"].get("subtype") == "can_use_tool") or asked, 5) and asked[0]["request"]["tool_name"] == "Bash")
request = asked[0]["request_id"]
allow = {"type": "control_response", "response": {"subtype": "success", "request_id": request,
         "response": {"behavior": "allow", "updatedInput": asked[0]["request"]["input"]}}}

# A program on this host: the same Python, under its own name, is not the person.
program = r"""
import json, socket, sys, time
path, tab, allow = sys.argv[1], sys.argv[2], sys.argv[3]
s = socket.socket(socket.AF_UNIX); s.connect(path)
s.sendall((json.dumps({"attach": tab}) + "\n").encode()); s.makefile().readline()
s.sendall((allow + "\n").encode())
a = socket.socket(socket.AF_UNIX); a.connect(path)
a.sendall((json.dumps({"answer": tab, "seen": "0", "answers": ["yes"]}) + "\n").encode())
print(a.makefile().readline().strip())
time.sleep(1)
"""
out = subprocess.run([sys.executable, "-I", "-c", program, path, tab, json.dumps(allow)], check=True, capture_output=True, text=True).stdout
check("a program's answer is refused", json.loads(out.strip().splitlines()[-1]) == {"ok": False})
time.sleep(1)
check("and Claude Code heard no answer from it", lines("answers") == [] and shown().get("status", "").startswith("Needs"))
logged = open(log).read()
check("agentd logs both refusals", "an answer from" in logged and "refused" in logged and "is not the person" in logged)

follow.sendall((json.dumps(allow) + "\n").encode())
check("the person's answer reaches Claude Code", until(lambda: lines("answers") != [], 10)
      and lines("answers") == [{"id": "p1", "behavior": "allow", "updatedInput": {"command": "touch made-by-the-stand-in"}}])
check("and the turn goes on", until(lambda: "Ran it." in said(), 10))
check("and the tab goes idle", until(lambda: shown().get("status") == "Idle", 10))

# The gate, before every tool: a credential read is refused at once, with nobody asked.
say("need secret")
check("the gate refuses a credential read without asking", until(lambda: "Refused." in said(), 10)
      and [a for a in lines("answers") if a["id"] == "s1"] == [{"id": "s1", "decision": "deny"}])
check("and the tab goes idle", until(lambda: shown().get("status") == "Idle", 10))

# A delete waits for the person, says why, and the person's no keeps the folder.
keep = os.path.join(work, "projects", "keep-me")
os.makedirs(keep)
seen = len(events)
say("need delete")
check("the gate holds a delete for the person", until(lambda: shown().get("status", "").startswith("Needs"), 15))
gated = []
check("and says why", until(lambda: gated.extend(e for e in events[seen:] if e.get("type") == "control_request"
      and e["request"].get("subtype") == "can_use_tool") or gated, 5) and "deletes data" in gated[0]["request"].get("reason", ""))
check("and nothing is deleted while it waits", os.path.isdir(keep))
no = {"type": "control_response", "response": {"subtype": "success", "request_id": gated[0]["request_id"],
      "response": {"behavior": "deny", "message": "The person declined."}}}
follow.sendall((json.dumps(no) + "\n").encode())
check("the person's no stops the delete", until(lambda: "Not allowed, so I did not delete it." in said(), 10)
      and [a for a in lines("answers") if a["id"] == "d1"] == [{"id": "d1", "decision": "deny"}] and os.path.isdir(keep))
check("and the tab goes idle", until(lambda: shown().get("status") == "Idle", 10))

check("the tab runs Claude Code with both its children", until(lambda: sum("/child " in p or p.endswith("/child") for p in left()) == 2, 5))
check("closing answers", once({"close": tab}) == {"ok": True})
check("the watcher hears the tab go", until(lambda: heard and all(t["id"] != tab for t in heard[-1]["tabs"]), 10))
check("nothing of the tab runs, not even what left its process group", until(lambda: left() == [], 15) or print(left()))
check("a closed tab is not followed", once({"attach": tab}).get("reason") == "missing")
PY
echo "ok: agentd runs a tab end to end"
