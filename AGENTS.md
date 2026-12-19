# agent

Read [README.md](README.md) first.

## Rules

- The product name is `agent`. The owner names each agent in the config file, so no other agent name goes in the code.
- The alint rules in `.alint/rules/` ban one private name in every line and file name. Do not weaken them. Write `KB` for the unit.
- Never collect, store or forward Claude credentials. Sign-in goes through the official `claude` login only.
- Do not weaken a safety default in [docs/safety.md](docs/safety.md). A new one gets a test with made-up targets: no test sends mail, deletes real data or reads a real secret.
- One host has one owner and one Claude account. Do not add account switching.
- A config change goes in `schema/`, `docs/config.md` and `examples/` in the same pull request. Add a file to `test/invalid/` for each new rule the schema enforces.
- Claude Code is pinned in `Sources/AgentKit/Config.swift` (`ClaudePin`). Move the pin only with `scripts/canary.sh <version>` green, and record the new first screen with `RECORD=1` if it changed on purpose.
- A test or comment never quotes a real conversation, host, account or incident: use made-up data.
- Documents use active voice and the README rules of [zyx1121/.github](https://github.com/zyx1121/.github).

## Verify

```sh
AGENT_CONFIG=test/fixtures/config.json swift test
test/agent-tasks-check.py
swift build -c release --product agentd && swift build -c release --product agent-tab && test/daemon-check.sh
test/safety-check.py
scripts/canary.sh
scripts/check-config.sh
scripts/check-alint-rules.sh
```

Swift 6.4 builds the code; the scripts need `pipx`, Node 22, tmux and curl, and the daemon check a user manager (`systemctl --user`). CI runs all of them on every pull request and on main.
