<!-- 翻译自 README.md(2026-12-19 版)。只翻 "For AI agents" 以上的章节，英文版更新时一起改。 -->

<div align="center">

<h1>agent</h1>

<p><strong>你自己的常驻 Claude Code agent：你取名、你登录、你跟它对话。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

[English](README.md) | [繁體中文](README.zh-TW.md) | **简体中文**

</div>

给想在自己的 Linux 主机上日夜运行 1 个 agent 的人。你给它取名，用自己的 Claude 账号登录，再从聊天或 GitHub issue 交代工作。

常驻程序 `agentd` 让 1 个主对话与它的工作标签页一直运行。每个标签页是 1 个 Claude Code 对话，由 `agent-tab` 在自己的 tmux 里操作。`agent-tasks` 把你开的 issue 变成工作标签页。`agent-web` 提供手机用的聊天网页，会发通知。

## 安装

在 Ubuntu 主机上，先给 agent 开一个没有 sudo 的用户：daemon 不在能变成 root 的用户下运行([docs/safety.md](docs/safety.md))。

```sh
sudo apt install -y tmux gh python3 systemd-container
sudo useradd -m -s /bin/bash agent && sudo loginctl enable-linger agent
sudo machinectl shell agent@                    # 切到那个用户，接下来都在这里运行
```

再用那个用户：

```sh
git clone https://github.com/zyx-tw/agent && cd agent
swift build -c release --static-swift-stdlib    # 需要 Swift 6.4
scripts/install.sh
mkdir -p ~/src && cd ~/src && claude             # 运行 1 次：完成设置、登录、信任 ~/src，再 /exit
gh auth login                                   # 用工单才需要：能读写你工单 issue 的账号
```

`install.sh` 安装这版测过的 Claude Code 版本，关闭它的自动更新，再启动 `agent` 与 `agent-tasks` 用户服务。`claude` 登录前，常驻程序只等待不动作。它从不读取或存放你的凭证。

改 `~/.config/agent/config.json` 给 agent 取名，再重启：`systemctl --user restart agent`。

## 跟它说话

在你自己的电脑上，能 ssh 到主机就行：

```sh
scripts/agent chat <host>
```

打字就是发消息。agent 问问题或要权限时，聊天会显示出来：用 `/1` 到 `/9` 回答，`/esc` 拒绝。只有 ssh 连接算你本人：主机上的程序不能替你回答。

用手机：打开聊天网页，在 ssh 连接里运行 `agent-web code`，把码输入网页。iPhone 要先把网页添加到主屏幕才收得到通知。设置与 HTTPS 见 [docs/web.md](docs/web.md)。

## 配置

1 个文件 `~/.config/agent/config.json` 设置 agent 的名字、主人、Claude 账号、工单 label 与路径。这个文件从不存放凭证。

```json
{
  "version": 1,
  "name": "Mochi",
  "owner": { "name": "Alex" }
}
```

| 键 | 设置 | 默认 |
|-----|------|---------|
| `name` | agent 的名字与代号 | 必填 |
| `owner.name` | agent 怎么称呼你 | 必填 |
| `account.email` | 主机必须使用的 Claude 账号 | 无 |
| `tasks.repos` | 哪些 repo 的 issue 会开工作标签页 | 不开工单 |
| `tasks.label` | 标示工单的 label | `agent` |
| `permissions.mode` | Claude Code 的权限模式。除了 `bypassPermissions`，每种都会先问你(agent 自己的工具除外) | `default` |
| `permissions.allow` | agent 不用问就能用的 Claude Code 规则，加在它自己的之后 | 无 |

全部的键、默认与规则：[docs/config.md](docs/config.md)。Schema：[schema/config.v1.schema.json](schema/config.v1.schema.json)。

给 AI agent 的信息在英文版：[README.md](README.md#for-ai-agents)。
