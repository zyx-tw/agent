<!-- 翻譯自 README.md(2026-12-19 版)。只翻 "For AI agents" 以上的章節，英文版更新時一起改。 -->

<div align="center">

<h1>agent</h1>

<p><strong>你自己的常駐 Claude Code agent：你取名、你登入、你跟它對話。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/agent/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/agent/actions)
[![License](https://img.shields.io/github/license/zyx-tw/agent?style=flat-square)](LICENSE)

[English](README.md) | **繁體中文** | [简体中文](README.zh-CN.md)

</div>

給想在自己的 Linux 主機上日夜跑 1 個 agent 的人。你替它取名，用自己的 Claude 帳號登入，再從聊天或 GitHub issue 交代工作。

常駐程式 `agentd` 讓 1 個主對話與它的工作分頁一直跑著。每個分頁是 1 個 Claude Code 對話，由 `agent-tab` 在自己的 tmux 裡操作。`agent-tasks` 把你開的 issue 變成工作分頁。`agent-web` 提供手機用的聊天網頁，會發通知。

## 安裝

在 Ubuntu 主機上，先給 agent 開一個沒有 sudo 的使用者：daemon 不在能變成 root 的使用者下執行([docs/safety.md](docs/safety.md))。

```sh
sudo apt install -y tmux gh python3 systemd-container
sudo useradd -m -s /bin/bash agent && sudo loginctl enable-linger agent
sudo machinectl shell agent@                    # 切到那個使用者，接下來都在這裡跑
```

再用那個使用者：

```sh
git clone https://github.com/zyx-tw/agent && cd agent
swift build -c release --static-swift-stdlib    # 需要 Swift 6.4
scripts/install.sh
mkdir -p ~/src && cd ~/src && claude             # 跑 1 次：完成設定、登入、信任 ~/src，再 /exit
gh auth login                                   # 用工單才要：能讀寫你工單 issue 的帳號
```

`install.sh` 裝上這版測過的 Claude Code 版本，關掉它的自動更新，再啟動 `agent` 與 `agent-tasks` 使用者服務。`claude` 登入前，常駐程式只等不動。它從不讀取或存放你的憑證。

改 `~/.config/agent/config.json` 替 agent 取名，再重啟：`systemctl --user restart agent`。

## 跟它說話

在你自己的電腦上，能 ssh 到主機就行：

```sh
scripts/agent chat <host>
```

打字就是傳訊息。agent 問問題或要權限時，聊天會顯示出來：用 `/1` 到 `/9` 回答，`/esc` 拒絕。只有 ssh 連線算你本人：主機上的程式不能替你回答。

用手機：打開聊天網頁，在 ssh 連線裡跑 `agent-web code`，把碼打進網頁。iPhone 要先把網頁加到主畫面才收得到通知。設定與 HTTPS 見 [docs/web.md](docs/web.md)。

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
| `permissions.mode` | Claude Code 的權限模式。除了 `bypassPermissions`，每種都會先問你(agent 自己的工具除外) | `default` |
| `permissions.allow` | agent 不用問就能用的 Claude Code 規則，加在它自己的之後 | 無 |

全部的鍵、預設與規則：[docs/config.md](docs/config.md)。Schema：[schema/config.v1.schema.json](schema/config.v1.schema.json)。

給 AI agent 的資訊在英文版：[README.md](README.md#for-ai-agents)。
