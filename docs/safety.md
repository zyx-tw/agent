# Safety defaults

An agent host runs Claude Code day and night with nobody watching each step. These defaults hold on every install, in every permission mode. Each one has a test that runs in CI with made-up targets only: no test sends mail, deletes real data or reads a real secret.

## What the agent never does without you

| Default | How it works | Test |
|---------|--------------|------|
| It sends no mail without your yes | The gate asks you before a mail command, a mail API or an MCP tool that sends, replies, forwards or posts | `GuardTests.mailWaitsForTheOwner` |
| It deletes nothing without your yes | The gate asks you before `rm`, `find -delete`, a destroying `git` command, `DROP TABLE`, an HTTP `DELETE`, and an MCP tool that deletes | `GuardTests.aDeleteWaitsForTheOwner` |
| It reads no credential | The gate and Claude Code's own deny rules refuse your Claude, GitHub, ssh, cloud and secret store files. You cannot allow it from chat either | `GuardTests.aCredentialIsNeverRead` |
| It cannot turn its own gates off | A change to its config, its settings, its programs or its service waits for you. A settings file cannot disable the gate | `GuardTests.theAgentCannotTurnItsOwnGatesOff` |
| It does not run as root | The daemon refuses root, and a user that can become root (sudo with no password, the docker group) | `PrivilegeTests` |

## The gate

`agent-tab guard` runs before every tool call as a Claude Code `PreToolUse` hook. The command line gives it to Claude Code, so no settings file can remove it. For each call it does one of 3 things:

1. It refuses a call that reads a credential.
2. It asks you about a call that sends mail, deletes data, or changes the agent's setup. You see the command and the reason in chat, and answer with `/1` (yes) or `/esc` (no). When nobody can be asked, the call does not run.
3. It passes every other call on to Claude Code's permission rules and mode.

`test/daemon-check.sh` runs the gate end to end with a stand-in Claude Code: a credential read is refused with nobody asked, and a delete waits until the person says no and then does not run.

The gate reads a shell command as words. It finds a command behind `sudo`, `xargs`, `bash -c`, `ssh <host>`, `find -exec`, `$(…)` and the agent's own `agent secret run` and `agent job`. It cannot see inside a script file or an encoded string. In every mode but `bypassPermissions`, Claude Code asks you before such a command anyway.

## Secrets

The agent uses a secret without reading it:

```sh
agent secret set GITHUB_TOKEN                               # you, over ssh: the value comes from standard input
agent secret run GITHUB_TOKEN -- gh api user                # the agent: the command gets the value in its environment
agent secret list                                           # names only
```

`agent secret run` masks each value, and its base64 form, in what the command prints. The store is `~/.config/agent/secrets`, mode 0700, one file per secret, mode 0600. The gate refuses any tool call that names it.

The agent and the store share one Unix user, so a program the agent writes and runs could still open the file. In every mode but `bypassPermissions` you approve each such command. For a stronger line, run the secrets' owner as another user.

## Allow list

Each conversation may use these without asking:

| Conversation | Allowed |
|--------------|---------|
| Home | Every tool of the host's own `agent` MCP server, and `agent report` |
| Work tab | `task_list`, `task_wait`, `task_done`, `tab_list`, and `agent report`. Filing a task asks you |
| Both | Your own rules from `permissions.allow` in the config |

Your rules never override the gate: a call the gate asks about still asks, and a credential stays unreadable.

## The host

| Default | Why | Test |
|---------|-----|------|
| One tab out of memory stops only that tab (`OOMPolicy=continue`) | Other tabs and the daemon keep running | `test/safety-check.py` |
| A daemon restart stops no tab (`KillMode=process`) | Each tab's bridge outlives the daemon, and the next daemon takes it over | `test/safety-check.py` |
| Each tab runs in its own cgroup (`Delegate=yes`) | Closing a tab stops everything it started | `test/safety-check.py` |
| Task tabs are capped (`tasks.maxTabs`, default 3) | Each tab holds a Claude Code process: 16 GB fits about 6 | `test/safety-check.py` |
| Long jobs run with `agent job <name> -- <command>` | A transient systemd unit outlives the tab and a restart | `test/safety-check.py` |
| The scratch sweep refuses a scratch folder that holds your home, projects or state | A wrong path cannot sweep your files | `test/agent-tasks-check.py` |
| Claude Code is pinned and checked by a screen canary | An update cannot change the screens the bridge reads unseen | `scripts/canary.sh` |
| Only an ssh session answers a question | A program on the host cannot approve for you | `EngineTests.onlySshdsSessionUnderRootIsThePerson` |

Use a host with 16 GB of memory or more. `install.sh` warns below that.

## Run the agent as its own user

Create a user for the agent with no sudo, and install as that user:

```sh
sudo useradd -m -s /bin/bash agent
sudo loginctl enable-linger agent
sudo machinectl shell agent@     # a login shell with a user session; then follow Install
```

To run it as a user that can become root anyway, set `"permissions": { "privileged": true }` in the config. The daemon then starts, and logs a warning.
