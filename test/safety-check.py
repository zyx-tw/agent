#!/usr/bin/env python3
"""Checks the host's safety defaults that live outside Swift, with stand-ins only: no real secret, no real unit.

- The secret store: a value goes in from standard input only, a command gets it in its environment, and what the
  command prints shows a mask in its place.
- Long jobs: `agent job` starts a transient systemd user unit, so a tab's close or a restart does not end the job.
- The service file: a restart of the daemon or one tab out of memory stops no other tab.
"""
import base64, json, os, stat, subprocess, sys, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
agent = os.path.join(root, "scripts", "agent")
work = tempfile.mkdtemp(prefix="agent-safety-")
failed = []


def expect(ok, what):
    print(("ok: " if ok else "FAIL: ") + what)
    if not ok:
        failed.append(what)


def run(*args, stdin="", env=None):
    return subprocess.run([sys.executable, agent, *args], input=stdin, capture_output=True, text=True,
                          env={**os.environ, "AGENT_SECRETS": work + "/secrets", **(env or {})})


# ---------- the secret store ----------

value = "made-up-value-7f3a9c"
out = run("secret", "set", "DEMO_TOKEN", stdin=value + "\n")
expect(out.returncode == 0 and value not in out.stdout + out.stderr, "set stores a value from standard input and never prints it")
path = work + "/secrets/DEMO_TOKEN"
expect(open(path).read() == value, "the stored value has no trailing newline")
expect(stat.S_IMODE(os.stat(path).st_mode) == 0o600, "a secret file is mode 0600")
expect(stat.S_IMODE(os.stat(work + "/secrets").st_mode) == 0o700, "the store is mode 0700")
expect(run("secret", "set", "lower-case", stdin="x").returncode != 0, "a name that is not an environment variable is refused")
expect(run("secret", "list").stdout.split() == ["DEMO_TOKEN"], "list prints names only")

shown = run("secret", "run", "DEMO_TOKEN", "--", "sh", "-c", 'echo "out $DEMO_TOKEN"; echo "err $DEMO_TOKEN" >&2')
expect(shown.returncode == 0, "run starts the command with the secret")
expect(value not in shown.stdout and "out [secret DEMO_TOKEN]" in shown.stdout, "the value is masked on standard output")
expect(value not in shown.stderr and "err [secret DEMO_TOKEN]" in shown.stderr, "the value is masked on standard error")
encoded = run("secret", "run", "DEMO_TOKEN", "--", "sh", "-c", 'printf %s "$DEMO_TOKEN" | base64')
expect(base64.b64encode(value.encode()).decode() not in encoded.stdout, "its base64 form is masked too")
used = run("secret", "run", "DEMO_TOKEN", "--", "sh", "-c", 'test "$DEMO_TOKEN" = "' + value + '" && echo same')
expect(used.stdout.strip() == "same", "the command gets the real value")
code = run("secret", "run", "DEMO_TOKEN", "--", "sh", "-c", "exit 7")
expect(code.returncode == 7, "run exits with the command's code")
missing = run("secret", "run", "NOT_STORED", "--", "true")
expect(missing.returncode != 0 and "agent secret set NOT_STORED" in missing.stderr, "a missing secret says how to store it")
expect(run("secret", "rm", "DEMO_TOKEN").returncode == 0 and not os.path.exists(path), "rm removes one secret")

# ---------- long jobs ----------

fake = work + "/systemd-run"
log = work + "/systemd-run.log"
with open(fake, "w") as f:
    f.write(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > {log}\n")
os.chmod(fake, 0o755)
assert os.access(fake, os.X_OK), "the stand-in systemd-run must exist before any run"
started = run("job", "build-1", "--", "make", "all", env={"AGENT_SYSTEMD_RUN": fake})
given = open(log).read().split("\n") if os.path.exists(log) else []
expect(started.returncode == 0 and given[:4] == ["--user", "--unit", "agent-job-build-1", "--collect"],
       "a job runs as its own user unit, agent-job-<name>")
expect(given[given.index("--") + 1:given.index("--") + 3] == ["make", "all"] if "--" in given else False,
       "the job's command reaches systemd-run as separate words")
expect(run("job", "Bad Name", "--", "true", env={"AGENT_SYSTEMD_RUN": fake}).returncode != 0, "a job name is checked")

# ---------- the service file ----------

unit = open(os.path.join(root, "systemd", "agent.service")).read().splitlines()
expect("KillMode=process" in unit, "a daemon restart stops only the daemon, never the tabs")
expect("OOMPolicy=continue" in unit, "one tab out of memory stops no other")
expect("Delegate=yes" in unit, "each tab gets a cgroup of its own")
schema = json.load(open(os.path.join(root, "schema", "config.v1.schema.json")))
tabs = schema["properties"]["tasks"]["properties"]["maxTabs"]
expect(tabs["maximum"] <= 16 and tabs["default"] <= 3, "task tabs are capped")

sys.exit(1 if failed else 0)
