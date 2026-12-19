<!-- 翻譯自 README.md(2026-12-19 版)。只翻 "For AI agents" 以上的章節，英文版更新時一起改。 -->

<div align="center">

<h1>agent</h1>

<p><strong>你自己的常駐 Claude Code agent：你取名、你登入、你跟它對話。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

[English](README.md) | **繁體中文** | [简体中文](README.zh-CN.md)

</div>

給想在自己的 Linux 主機上日夜跑 1 個 agent 的人。你替它取名，用自己的 Claude 帳號登入，再從聊天或 GitHub issue 交代工作。

這個 repo 剛起步。目前只有設定檔格式。常駐程式、網頁聊天與安裝腳本接著做。

## 設定

1 個檔案 `~/.config/agent/config.json` 設定 agent 的名字、主人、Claude 帳號、工單 label 與路徑。這個檔案從不存放憑證。

```json
{
  "version": 1,
  "name": "Mochi",
  "owner": { "name": "Alex" }
}
```

| 鍵 | 設定 | 預設 |
|-----|------|---------|
| `name` | agent 的名字與代號 | 必填 |
| `owner.name` | agent 怎麼稱呼你 | 必填 |
| `account.email` | 主機必須使用的 Claude 帳號 | 無 |
| `tasks.repos` | 哪些 repo 的 issue 會開工作分頁 | 不開工單 |
| `tasks.label` | 標示工單的 label | `agent` |

全部的鍵、預設與規則：[docs/config.md](docs/config.md)。Schema：[schema/config.v1.schema.json](schema/config.v1.schema.json)。

給 AI agent 的資訊在英文版：[README.md](README.md#for-ai-agents)。
