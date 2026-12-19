# Config file

An agent host has one config file: `~/.config/agent/config.json`. The schema is [schema/config.v1.schema.json](../schema/config.v1.schema.json) (JSON Schema 2020-12).

The file holds names, one account identifier, paths and task settings. It never holds a credential. You sign in with the official `claude` login, and the credentials stay where `claude` keeps them.

## Example

```json
{
  "$schema": "https://raw.githubusercontent.com/zyx-tw/agent/main/schema/config.v1.schema.json",
  "version": 1,
  "name": "Mochi",
  "owner": { "name": "Alex", "github": "alex-example" },
  "account": { "email": "alex@example.com" },
  "tasks": { "repos": ["alex-example/tasks"], "label": "mochi" }
}
```

The smallest valid file has `version`, `name` and `owner.name`: see [examples/minimal.json](../examples/minimal.json).

## Keys

| Key | Sets | Default |
|-----|------|---------|
| `version` | Format version. Always `1` | required |
| `name` | The agent's name: 1 letter, then up to 31 letters, digits or `-`. Its lowercase form is the handle and the tab tag | required |
| `owner.name` | How the agent addresses you | required |
| `owner.github` | Your GitHub login. Only issues this login opens are tasks | required with `tasks` |
| `account.email` | Your Claude account. The daemon starts no tab while `claude` uses another account | none (no check) |
| `tasks.repos` | Repositories with task issues, as `owner/repo` | tasks off |
| `tasks.label` | The label that marks a task. A task that waits for you gets `waiting-<label>` | `agent` |
| `tasks.maxTabs` | Most task tabs open at once (1 to 16) | `3` |
| `tasks.perHour` | Most task tabs started in one hour (1 to 60) | `4` |
| `paths.state` | Daemon state: tabs, tasks and logs | `~/.local/state/agent` |
| `paths.memory` | The agent's memory, one Markdown file per fact | `~/.local/share/agent/memory` |
| `paths.projects` | The folder every conversation starts in, and where tabs clone repositories. Trust it once with `claude` | `~/src` |
| `paths.scratch` | One folder per task. The daemon deletes it 1 day after the task closes | `~/.cache/agent/scratch` |
| `paths.socket` | The daemon's Unix socket | `$XDG_RUNTIME_DIR/agent.sock` |
| `permissions.mode` | Claude Code's permission mode for every conversation: `default`, `acceptEdits`, `plan` or `bypassPermissions`. Every mode but `bypassPermissions` sends each permission request to you, except for the agent's own tools (the `agent` MCP tools and `agent report`) | `default` |
| `permissions.allow` | Claude Code permission rules the agent may use without asking, added to its own (for example `Bash(npm test)`). The gates in [safety.md](safety.md) still ask | none |
| `permissions.privileged` | Let the agent run as a user that can become root: sudo with no password, or the docker, lxd, incus-admin, libvirt or kvm-admin group. The daemon refuses such a user otherwise, and root always | `false` |
| `web.listen` | Where the chat page (`agent-web`) listens, as `host:port`. A proxy in front gives it HTTPS: see [docs/web.md](web.md) | `127.0.0.1:8790` |
| `web.theme` | A theme file for the chat page: its colors in light and dark, and its font. See [docs/web.md](web.md) | the page's own `theme.json` |
| `codex` | Whether home may open Codex tabs. Codex needs its own official login | `false` |

## Rules

- An unknown key fails the schema. A typo then shows at once, and a token field cannot slip in.
- A path may start with `~` for your home folder and may use `$XDG_RUNTIME_DIR`. No other expansion applies.
- `tasks` needs `owner.github`. Without it, anyone who can label an issue in `tasks.repos` could start a tab.
- `bypassPermissions` lets the agent run any tool without asking, except at Claude Code's own safety checks, your ask rules and the host's gates. Use it only on a host where the agent may do anything your user can.
- In every mode the agent asks before it sends mail, deletes data, uses a stored secret or changes its own setup, and its tools refuse to read a credential: [safety.md](safety.md).
- One host has one owner and one Claude account. The product does not switch between accounts.
- A change to the format gets a new schema file, `config.v2.schema.json`, and a new `version`.

## Check a file

```sh
pipx run check-jsonschema --schemafile schema/config.v1.schema.json ~/.config/agent/config.json
```

The output is `ok -- validation done` for a valid file.
