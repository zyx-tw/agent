<!-- 翻译自 README.md(2026-12-19 版)。只翻 "For AI agents" 以上的章节，英文版更新时一起改。 -->

<div align="center">

<h1>agent</h1>

<p><strong>你自己的常驻 Claude Code agent：你取名、你登录、你跟它对话。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

[English](README.md) | [繁體中文](README.zh-TW.md) | **简体中文**

</div>

给想在自己的 Linux 主机上日夜运行 1 个 agent 的人。你给它取名，用自己的 Claude 账号登录，再从聊天或 GitHub issue 交代工作。

这个 repo 刚起步。目前只有配置文件格式。常驻程序、网页聊天与安装脚本接着做。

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

全部的键、默认与规则：[docs/config.md](docs/config.md)。Schema：[schema/config.v1.schema.json](schema/config.v1.schema.json)。

给 AI agent 的信息在英文版：[README.md](README.md#for-ai-agents)。
