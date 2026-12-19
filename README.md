<div align="center">

<h1>agent</h1>

<p><strong>Your own always-on Claude Code agent: you name it, you sign in, you talk to it.</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

**English** | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

</div>

For a person who wants one agent that runs on their own Linux host day and night. You pick its name, sign in with your own Claude account, and send it work from chat or from GitHub issues.

The daemon, `agentd`, keeps one home conversation and its work tabs running. Each tab is a Claude Code conversation that `agent-tab` drives in its own tmux. `agent-tasks` turns the issues you open into work tabs. `agent-web` serves a chat page for your phone, with notifications.

## Install

On an Ubuntu host, first make a user for the agent with no sudo: the daemon refuses to run as a user that can become root ([docs/safety.md](docs/safety.md)).

```sh
sudo apt install -y tmux gh python3 systemd-container
sudo useradd -m -s /bin/bash agent && sudo loginctl enable-linger agent
sudo machinectl shell agent@                    # a shell as that user; the rest runs there
```

Then, as that user:

```sh
git clone https://github.com/zyx-tw/agent && cd agent
swift build -c release --static-swift-stdlib    # needs Swift 6.4
scripts/install.sh
mkdir -p ~/src && cd ~/src && claude             # once: finish setup, sign in, trust ~/src, /exit
gh auth login                                   # for tasks: an account that can read and close your task issues
```

`install.sh` installs Claude Code at the version this release was tested with, turns its own updates off, and starts the `agent` and `agent-tasks` user services. The daemon waits until `claude` is signed in. It never reads or stores your credentials.

Edit `~/.config/agent/config.json` to name your agent, then restart it: `systemctl --user restart agent`.

## Talk to it

From your own computer, with ssh access to the host:

```sh
scripts/agent chat <host>
```

Type a message to send it. When the agent asks a question or a permission, the chat shows it: answer with `/1` to `/9`, or decline with `/esc`. Only an ssh session counts as you: a program on the host cannot answer for you.

From your phone: open the chat page, run `agent-web code` in an ssh session, and type the code into the page. On iPhone, add the page to the Home Screen first to get notifications. Setup and HTTPS: [docs/web.md](docs/web.md).

A work tab tells home something with `agent report "<words>"`.

## Configuration

One file, `~/.config/agent/config.json`, sets the agent's name, its owner, the Claude account, the task label and the paths. The file never holds a credential.

```json
{
  "version": 1,
  "name": "Mochi",
  "owner": { "name": "Alex" }
}
```

| Key | Sets | Default |
|-----|------|---------|
| `name` | The agent's name and handle | required |
| `owner.name` | How the agent addresses you | required |
| `account.email` | The Claude account the host must use | none |
| `tasks.repos` | Repositories whose issues start work tabs | tasks off |
| `tasks.label` | The label that marks a task | `agent` |
| `permissions.mode` | Claude Code's permission mode. Every mode but `bypassPermissions` asks you first, except for the agent's own tools | `default` |
| `permissions.allow` | Claude Code rules the agent may use without asking, added to its own | none |

All keys, defaults and rules: [docs/config.md](docs/config.md). Schema: [schema/config.v1.schema.json](schema/config.v1.schema.json).

## Safety

In every permission mode, the agent asks you before it sends mail, deletes data, uses a stored secret or changes its own setup. Its tools refuse to read a credential, and `agent secret run` masks a secret's value in what the command prints. The daemon refuses to run as root or as a user that can become root. Every default, its test and its limits: [docs/safety.md](docs/safety.md).

## For AI agents

Facts for coding agents and LLM tools. The rules for changing the code are in [AGENTS.md](AGENTS.md).

- **Summary**: An always-on Claude Code agent for one owner on one Linux host.
- **Type**: service
- **Interfaces**: Unix socket of `agentd` (JSON lines, see `Sources/agentd/Socket.swift`); MCP server `agent` (`agent-tasks mcp`); CLI `agent`; HTTP chat page `agent-web` (see docs/web.md)
- **Install**: `swift build -c release --static-swift-stdlib && scripts/install.sh`
- **Run**: `systemctl --user start agent agent-tasks`
- **Verify**: `swift test`, `test/agent-tasks-check.py`, `test/safety-check.py`, `scripts/canary.sh`, `scripts/check-config.sh`
- **Claude Code**: pinned in `Sources/AgentKit/Config.swift` (`ClaudePin`); `scripts/canary.sh latest` checks the newest release
- **Config**: `~/.config/agent/config.json`, schema `schema/config.v1.schema.json`
- **Secrets**: none in the config. Claude sign-in stays with the official `claude` login; other secrets go in `agent secret`, which the agent can use but not read
- **Safety**: a gate on every tool call (`agent-tab guard`, `Sources/AgentKit/Guard.swift`); defaults and tests in `docs/safety.md`
- **Limits**: One owner and one Claude account per host.

## Development

```sh
git clone https://github.com/zyx-tw/agent && cd agent
AGENT_CONFIG=test/fixtures/config.json swift test
test/agent-tasks-check.py
test/safety-check.py
scripts/canary.sh
scripts/check-config.sh
scripts/check-alint-rules.sh
```

CI runs all of them on every pull request, and `scripts/canary.sh latest` each day. The canary installs a Claude Code release with no sign-in and checks the flags, settings and first screen the daemon depends on. A change shows up there before anyone moves the pin.

## License

[MIT](LICENSE)
