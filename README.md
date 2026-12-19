<div align="center">

<h1>agent</h1>

<p><strong>Your own always-on Claude Code agent: you name it, you sign in, you talk to it.</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

**English** | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

</div>

For a person who wants one agent that runs on their own Linux host day and night. You pick its name, sign in with your own Claude account, and send it work from chat or from GitHub issues.

The repo is at its start. Today it holds the config file format. The daemon, web chat and install script come next.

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

All keys, defaults and rules: [docs/config.md](docs/config.md). Schema: [schema/config.v1.schema.json](schema/config.v1.schema.json).

## For AI agents

Facts for coding agents and LLM tools. The rules for changing the code are in [AGENTS.md](AGENTS.md).

- **Summary**: An always-on Claude Code agent for one owner on one Linux host. Today the repo holds its config format.
- **Type**: service
- **Interfaces**: none yet
- **Install**: none yet
- **Run**: none yet
- **Verify**: `scripts/check-config.sh && scripts/check-alint-rules.sh`
- **Config**: `~/.config/agent/config.json`, schema `schema/config.v1.schema.json`
- **Secrets**: none. Claude sign-in stays with the official `claude` login
- **Limits**: One owner and one Claude account per host.

## Development

```sh
git clone https://github.com/zyx-tw/agent && cd agent
scripts/check-config.sh
scripts/check-alint-rules.sh
```

CI runs both scripts on every pull request. They test the schema against the examples and the bad files, and prove that the alint rules block the private name.

## License

[MIT](LICENSE)
