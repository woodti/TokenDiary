<p align="center"><img src="docs/icon.png" width="112" alt="Token 日记图标"></p>
<h1 align="center">Token 日记 · TokenDiary</h1>
<p align="center"><b>专为 Mac 打造的 AI 用量统计</b><br>看清 Claude Code、Codex、Antigravity 和 OpenCode 用了多少 token、花在哪、还剩多少额度。</p>

![主界面（演示数据）](docs/images/overview.png)

## 能看到什么

- **用了多少**：今天、近 7 天、近 30 天或全部，按模型、项目、账号分开看，还能折算成 API 价格。
- **还剩多少**：Claude Code、Codex 和 Antigravity 的剩余额度和重置时间，快用完时会标红。
- **用得多勤**：每日活跃热力图、连续使用天数。
- **随时看一眼**：菜单栏直接显示今天的用量，或者最低剩余额度。
- **晒一张图**：一键生成用量卡片，复制就能发。卡片不含账号信息，金额和项目名可以关掉。

<img src="docs/images/card.png" width="300" alt="分享卡片（演示数据）">

所有数据只存在这台 Mac 上，不需要注册，也不上传。日志以后被清理了，已经统计过的用量还在。

## 支持的工具

| 工具 | 用量 | 剩余额度 |
| --- | --- | --- |
| Claude Code（终端和 Claude 桌面版） | ✓ | 终端版 |
| Claude Cowork 本地任务 | ✓ | — |
| Codex | ✓ | ✓ |
| Antigravity 和 agy | ✓ | 打开时 |
| OpenCode | ✓ | — |

Claude、ChatGPT、Gemini 应用里的普通聊天不会在本机留下 token 数量，所以统计不到。

## 安装

需要 Apple 芯片的 Mac，macOS 26 或更新版本。

用 Homebrew：

```sh
brew install --cask woodti/tap/tokendiary
```

或者[下载 DMG](https://dl.woodui.com/tokendiary/TokenDiary.dmg)，把应用拖进“应用程序”。

打开后会自动读取已有的使用记录，不用设置。以后有新版本，应用里会提示，点一下就能更新。

系统还没到 macOS 26？可以继续用旧版 [QuotaBar 0.2.8](https://github.com/woodti/TokenDiary/releases/tag/v0.2.8)，它只显示剩余额度。

## 使用

| 想做什么 | 怎么做 |
| --- | --- |
| 换时间范围 | `⌘1` 到 `⌘4` |
| 只看某个模型、项目或账号 | 在对应页面双击那一行，或用工具栏的筛选 |
| 给账号起名字 | 在“账号”页右键 → 重命名 |
| 生成分享卡片 | `⇧⌘S` |
| 导出表格 | `⌘E` |
| 不算缓存读取 | `⇧⌘K` |
| 检查更新 | 菜单栏“Token 日记”→“检查更新…”，或在设置里 |

**Codex 额度**会自动显示，前提是用 ChatGPT 账户登录过 Codex。

**Antigravity 额度**在 Antigravity 或 agy 打开时自动显示。

**Claude Code 额度**需要在“额度”页点一次“接入”，之后在终端里使用 Claude Code 时更新。只用 Claude 桌面版的话暂时看不到额度，用量统计不受影响。

## 常见问题

**1.0.0 怎么更新？** 这一版还不能自己更新，请重新下载安装一次，或运行 `brew upgrade --cask tokendiary`。数据会保留。

**金额是我实际花的钱吗？** 不是。它按官方 API 标准价折算，方便了解订阅值不值；没有公开价格的模型不会算进去。

**为什么有“未知账号”？** 终端里的 Claude Code 不记录账号，安装本应用之前的记录没法判断属于谁，所以不猜。Antigravity 和 OpenCode 的记录里没有账号，各算作一个，可以自己改名。

**以前用的是 QuotaBar？** 这是它的新版本，会自动带上原来的额度历史。Claude Code 需要重新接入一次。

[反馈问题](https://github.com/woodti/TokenDiary/issues) · MIT 许可
