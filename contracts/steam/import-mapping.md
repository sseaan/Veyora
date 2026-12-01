# Steam 导入映射

## 1. 凭据

| 值 | 存放 | 是否同步 |
| --- | --- | --- |
| SteamID64 | 本地设置表（可同步显示名） | 否（可不加密，但不进同步对象） |
| Steam Web API Key | macOS Keychain / HarmonyOS 安全存储 | **绝不** |
| 用户资料可见性 | 仅内存 | 否 |

API Key 不进入数据库、日志、导出文件、同步操作与夹具。日志只允许出现 SteamID 的哈希前 8 位。

## 2. 请求

```text
GET https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/
    ?key=<API_KEY>
    &steamid=<STEAMID64>
    &include_appinfo=1
    &include_played_free_games=1
    &format=json
```

用户资料为私有时，接口返回空 `response`（不含 `games`）。必须区分：

| 情况 | 判定 | 用户提示 | 可重试 |
| --- | --- | --- | --- |
| 401/403 | Key 无效 | "API Key 无效或已撤销" | 否 |
| 200 且 `response` 无 `games` | 资料私有 / 无游戏 | "无法读取游戏库：资料可能为私有" | 是（用户改设置后） |
| 429 | 限流 | "Steam 限流，稍后再试" | 是，指数退避 |
| 5xx / 超时 | 网络或 Steam 故障 | "Steam 暂时不可用" | 是 |

任何失败都不得删除或修改已有本地游戏。

## 3. 字段映射

| Steam 字段 | Game 字段 | 说明 |
| --- | --- | --- |
| `appid` | `sourceGameId` | 字符串化；去重键 `steam:<appid>` |
| `name` | `title` | 缺失时用 `App <appid>`，并标记为低置信度 |
| `appid`（派生） | `coverURL` | 竖版封面：`https://cdn.cloudflare.steamstatic.com/steam/apps/<appid>/library_600x900.jpg`；宽幅 hero 由客户端按同一 appid 派生 |
| — | `source` | 固定 `steam` |
| — | `platformNames` | 固定 `["Steam"]` |
| `playtime_forever` | `importedPlaytimeSeconds` | 分钟 × 60 |
| `playtime_2weeks` | 不存 | 仅用于导入报告展示"最近两周"，不生成会话 |
| `rtime_last_played` | 不存 | 不生成会话；不推断完成状态 |
| — | `status` | 新建时固定 `backlog` |
| — | `rating` / `tags` / `notes` / `startedAt` / `completedAt` | 不导入，保持用户值 |

类型、发行年份等元数据需要额外接口（如 `appdetails`），首版不请求；`genres`、`releaseYear` 保持 `null`，除非用户手动填写。

## 4. 合并规则

对每个 Steam 项目：

```text
existing = find(source == steam && sourceGameId == appid)
if existing == null:
    创建新游戏（status = backlog，imported = playtime_forever * 60）
    计数 added
else if existing.deletedAt != null:
    跳过，计数 skipped（不复活用户删除的游戏）
else:
    只更新导入字段：title（仅当用户从未改过标题）、coverURL、importedPlaytimeSeconds
    计数 updated 或 unchanged
```

"用户是否改过标题"由字段版本判断：如果 `title` 的版本戳作者不是导入流程（导入使用固定伪设备 ID `steam-import` 不合法，改用 `importedAt` 记录 + 用户编辑标记），实现采用：

- 导入时把 `title` 版本戳记为 `{deviceId: 本机, counter: 本次导入的 tick}`。
- 再次导入时，若 `title` 的版本戳不等于"上次导入写入的戳"（即用户或同步改过），则不覆盖标题。
- 客户端需要在 `Game` 之外保存 `importSnapshot`：`{titleStamp, coverURLStamp, importedStamp}`。首版将其存为本地表 `import_marks(entity_id, field, device_id, counter, imported_at)`。

任何情况下都**不得**覆盖：`title`（用户改过时）、`status`、`rating`、`tags`、`startedAt`、`completedAt`、`importedPlaytimeSeconds` 之外的本地会话。

## 5. 预览与报告

导入分两阶段：

1. **预览**（无写入）：新增 N、将更新 M、跳过 K（已删除/无名称）、失败 F，以及每个失败的原因。用户可取消。
2. **执行**：逐项写入；单项失败不中断整体，最后给出报告。

报告结构：

```json
{
  "startedAt": "…",
  "finishedAt": "…",
  "added": 42,
  "updated": 7,
  "unchanged": 120,
  "skipped": [{"appId": "123", "reason": "deleted_locally"}],
  "failed": [{"appId": "456", "reason": "cover_download_failed", "retryable": true}],
  "totalImportedSeconds": 123456
}
```

报告保留在本地，可被用户导出为 JSON；报告中不含 API Key。

## 6. 明确不支持

- 导入历史逐次会话（Steam 不提供）。
- 用 `playtime_forever` 生成"虚拟会话"或伪造播放日期。
- 推断"已完成"状态。
- 成就、截图、好友、评论。
