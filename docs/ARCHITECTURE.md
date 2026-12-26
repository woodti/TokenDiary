# 架构

开源（MIT），免费，通过 GitHub Release DMG 和 Homebrew 分发。纯 Swift，唯一的第三方依赖是界面层用来更新应用的 Sparkle。

- `TokenDiaryCore`：日志解析、SQLite、统计、定价、额度。不依赖界面。
- `TokenDiary`：SwiftUI 界面、菜单栏、分享卡片。

## 数据流

`UsageEngine`（actor）是唯一入口。`scan()` 每分钟扫一次日志，只读新增的完整行；`report()` 和 `activity()` 出统计。

| 来源 | 位置 | 去重 |
| --- | --- | --- |
| Claude Code | `~/.claude*/projects/**/*.jsonl` | 消息 ID + 请求 ID。一条回复会写多行，恢复会话还会跨文件复制 |
| Codex | `~/.codex*/{sessions,archived_sessions}/**/*.jsonl` | 时间戳 + 累计值 + 本次用量。累计值没变的 `token_count` 不算 |
| Claude Cowork | `~/Library/Application Support/Claude{,-3p}/local-agent-mode-sessions/**/.claude/projects/` | 同 Claude Code，项目统一记为 Cowork |
| Antigravity | `~/.gemini/antigravity{,-cli,-ide}/conversations/*.db` | 回复 ID |
| OpenCode | `~/.local/share/opencode/opencode*.db` | 消息创建时间 + 模型 |

读 SQLite 来源（`StoreReader`）要注意：

- Antigravity 分叉会话时会整段复制历史，同一次调用最多见过 23 份，**不能按“会话 + 回复 ID”去重**。所属会话取记录里的 `cascade_id`。
- 会话正常关闭后没有 `-wal` 文件，普通只读方式打不开，要加 `immutable=1`。
- 新内容先写进 `-wal`，判断文件有没有变化要把它一起算上。
- 正在生成的调用可能先写一部分，同一主键出现更大的数值时更新。
- Antigravity 的 protobuf 字段号是逆向得到的，见 `StoreReaders.swift`；旧版加密的 `.pb` 会话读不了。

口径：`input` 不含缓存，`output` 含推理，总量 = 输入 + 输出 + 缓存读取 + 缓存写入。

### 账号

- Codex：`session_meta.creator_account_id`。
- Claude：桌面版按 `~/Library/Application Support/Claude/claude-code-sessions/<账号>/<组织>/` 里的 `cliSessionId` 对应；终端会话从应用第一次看到当前登录账号起算，更早的记为未知。
- Antigravity、OpenCode：记录里没有账号，整个来源算一个。
- Claude 日志 `api-request.account` 每个会话一个值，不是账号，不能用。

### 定价

`Pricing.swift` 是官方 API 标准价的快照，区分 5 分钟和 1 小时缓存写入，以及长上下文分档。改价格时把 `Pricing.version` 加一，启动时会重算全部记录。未知模型的 `cost` 为 NULL，不当成 0。

### 额度

- Codex：短暂启动 `codex app-server`，调用 `account/rateLimits/read`，每 5 分钟一次。
- Antigravity：读 `~/.gemini/*/daemon/hub_*.json` 找到正在运行的本机服务，只向 127.0.0.1 请求 `RetrieveUserQuotaSummary`。
- Claude：官方 `statusLine` 命令传入的 `rate_limits`。用户点接入才改 `settings.json`，改前备份，并转发原有的状态栏命令。
- 自定义：`Providers/*.json`，格式见下。
- 超过 15 分钟没更新的额度标为旧数据，过了重置时间不自行假设恢复。

## 存储

`~/Library/Application Support/TokenDiary/`，目录权限 0700。

`usage.sqlite`（WAL，`PRAGMA user_version` 为结构版本，当前 1）：

- `events`：每条回复一行，`key` 为去重主键；`metadata` 预留扩展。
- `files`：每个日志文件的大小、修改时间、已读位置、解析上下文。
- `accounts`：账号 ID、显示名、用户起的别名。
- `quota_samples`：额度历史。
- `meta`：导入标记、价格表版本、当前登录账号起始时间。

不保存提示词、回复、代码或凭证。首次启动读取一次 QuotaBar 的 `history.json` 和 `Providers/`，原文件不动。

自定义额度文件：

```json
{
  "id": "example", "name": "示例服务", "observedAt": "2026-01-01T00:00:00Z",
  "windows": [{ "id": "month", "label": "本月", "usedPercent": 40, "resetsAt": "2026-02-01T00:00:00Z" }]
}
```

## 开发

```sh
swift test
./scripts/build-app.sh
open -n dist/TokenDiary.app --args --demo          # 虚构数据；加 --dark 深色，加 --panel 显示菜单栏面板
```

## 更新与发布

- 界面层用 Sparkle（`AppUpdater`），Core 不依赖它。打包时只保留 arm64 和中英文，去掉沙盒才需要的 XPC 服务，主程序去掉调试符号（另存 `dist/*.dSYM`）。
- 更新信息 `https://dl.woodui.com/tokendiary/appcast.xml` 和安装包都在 Cloudflare R2。应用按构建号（提交数）比较新旧。
- 更新包要通过两道校验：`Resources/update-public-key.txt` 对应的 EdDSA 签名，以及同一个 Developer ID 签名。私钥只在钥匙串里（账户名 `com.woodui.tokendiary`），丢了就没法再给老版本推送更新，要备份，不能重新生成。
- 后台自动查到更新时不弹窗，在菜单栏面板里提示。

发版：

1. 在 `docs/CHANGELOG.md` 写好这一版的说明并提交。
2. `VERSION=x NOTARY_PROFILE=notary ./scripts/build-app.sh`，签名、公证、生成 DMG。
3. 发 GitHub Release（只放 DMG），更新 Homebrew cask。
4. `VERSION=x PUBLISH=1 ./scripts/publish-update.sh`，上传安装包并发布更新信息。
