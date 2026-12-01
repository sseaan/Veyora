# Steam 导入映射

## 1. 凭据

| 值 | 存放 | 是否同步 |
| --- | --- | --- |
| SteamID64 | 本地设置表 `steam.steamID` | 否（不加密，但不进同步对象） |
| Steam Web API Key | macOS Keychain / HarmonyOS Asset Store（`steam.apiKey`） | **绝不** |
| 用户资料可见性 | 仅内存 | 否 |

- SteamID64 必须是 17 位数字（`^[0-9]{17}$`）。
- API Key 格式为 32 位十六进制，但格式校验不能代替服务端校验；最终以 `401/403` 为准。
- API Key 不进入数据库、日志、导出文件、同步操作与夹具。日志最多出现 SteamID 的 SHA-256 前 8 位。

## 2. 请求

所有请求使用 `GET`，`Accept: application/json`，超时 20 秒，指数退避（最多 3 次），
且同一客户端串行发送（Steam Web API 对单 Key 有速率限制，不并发轰炸）。

### 2.1 验证凭据与资料

```text
GET https://api.steampowered.com/ISteamUser/GetPlayerSummaries/v2/
    ?key=<API_KEY>
    &steamids=<STEAMID64>
    &format=json
```

- `response.players` 为空或缺失 ⇒ SteamID 不存在或资料不可见。
- 该请求只用于验证与展示 `personaname` / `avatar` / `profileurl`，不写入游戏库。

### 2.2 游戏库

```text
GET https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/
    ?key=<API_KEY>
    &steamid=<STEAMID64>
    &include_appinfo=1
    &include_played_free_games=1
    &format=json
```

### 2.3 商店元数据（按需，不在导入阶段调用）

```text
GET https://store.steampowered.com/api/appdetails
    ?appids=<APPID>
    &l=english
    &filters=basic,genres,release_date
```

见 §6。

## 3. 错误与判定

| 情况 | 判定 | 用户提示 | 可重试 |
| --- | --- | --- | --- |
| `401` / `403` | Key 无效或已撤销 | "API Key 无效或已撤销" | 否 |
| `200` 且 `response` 无 `games` 键 | 资料私有 / 无权限 | "无法读取游戏库：资料可能为私有" | 是（用户改设置后） |
| `200` 且 `game_count = 0` | 空库 | "这个账号没有可导入的游戏" | 否 |
| `429` | 限流 | "Steam 限流，稍后再试" | 是，指数退避 |
| `5xx` / 超时 / DNS | Steam 或网络故障 | "Steam 暂时不可用" | 是 |
| SteamID 格式错误 | 本地校验 | "SteamID 必须是 17 位数字" | 否 |
| `appdetails.success = false` | 商店无数据 | "Steam 没有提供该游戏的商店信息" | 是（手动重试） |

任何失败都不得删除或修改已有本地游戏。API Key 与完整请求 URL 不进入日志。

## 4. 字段映射

| Steam 字段 | Game 字段 | 归属 | 说明 |
| --- | --- | --- | --- |
| `appid` | `sourceGameId` | 导入 | 字符串化；去重键 `steam:<appid>` |
| `name` | `title` | 导入，但受标记保护 | 缺失时用 `App <appid>`，标记为低置信度 |
| `appid`（派生） | `coverURL` | 导入 | `https://cdn.cloudflare.steamstatic.com/steam/apps/<appid>/header.jpg`；竖版/宽幅由客户端按同一 appid 派生 |
| — | `source` | 导入 | 固定 `steam` |
| — | `platformNames` | 导入 | 至少包含 `Steam`，不删除用户加的平台 |
| `playtime_forever` | `importedPlaytimeSeconds` | 导入 | 分钟 × 60 |
| `playtime_2weeks` | 不存 | — | 仅用于导入报告展示"最近两周" |
| `rtime_last_played` | 不存 | — | 不生成会话；不推断完成状态 |
| — | `status` | 用户 | 新建时固定 `backlog`，之后只由用户改 |
| — | `rating` / `tags` / `notes` / `startedAt` / `completedAt` | 用户 | 导入永不写入 |
| — | `coverArtURL` / `heroArtURL` / `artworkAttribution` / `artworkSourceURL` | 用户 | 由 SteamGridDB 选择写入，导入永不覆盖 |
| `appdetails.genres` | `genres` | 导入（按需） | 仅在成功获取且非空时更新 |
| `appdetails.release_date.date` | `releaseYear` | 导入（按需） | 从任意语言日期中提取 4 位年份 |
| `appdetails.header_image` | `coverURL` | 导入（按需） | 仅当非空且与现值不同 |

`importedPlaytimeSeconds` 与本地手动会话分开统计；任何情况下都不把累计时长拆成"虚拟会话"。

## 5. 合并规则

```text
existing = find(source == steam && sourceGameId == appid)

if existing == null:
    创建（status = backlog，imported = playtime_forever * 60）
    steam_title_at_import = 导入的 name
    → added

else if existing.deletedAt != null:
    → skipped（deleted_locally，不复活）

else:
    可更新字段（仅当值变化时产生一次 update 操作）：
      source、sourceGameId（防御性）、platformNames、coverURL、
      importedPlaytimeSeconds、genres、releaseYear
    title 仅在以下条件同时满足时更新：
      steam_title_at_import 非空
      且 existing.title == steam_title_at_import
    没有任何字段变化 ⇒ unchanged
```

- `steam_title_at_import` 是本机列，只在导入时写入；缺失表示"未知"，按"保护用户标题"处理。
- 每次更新通过正常操作日志写入（字段版本 +1），因此跨设备可合并，冲突规则与其他编辑一致。
- 导入是幂等的：对同一份 Steam 库重复执行，第二次只会产生 `unchanged`。

## 6. 按需元数据（`appdetails`）

- **导入阶段不请求**：导入只写库与时长；元数据在游戏详情页首次打开或用户点击"刷新元数据"时拉取。
- 缓存：`steam_metadata_at` 记录成功时间；7 天内自动请求跳过，用户手动刷新不受限制。
- 更新规则（仅 `source = steam`）：
  - `genres`：仅当返回非空列表；
  - `releaseYear`：仅当能从 `release_date.date` 解析出 1950–2200 的年份；
  - `coverURL`：仅当 `header_image` 非空；
  - 不触碰用户字段与 `coverArtURL` / `heroArtURL`。
- `appdetails.type != "game"`（DLC、软件、原声）时仍更新元数据，但在界面标注 Steam 的分类，不删除游戏。
- 失败只显示一次可重试提示，不修改任何字段，不写 `steam_metadata_at`。

## 7. SteamDB 外链

SteamDB **不是数据源**（没有公开 API，抓取页面违反其条款且会被 Cloudflare 拦截）。客户端只提供外链：

| 目标 | URL |
| --- | --- |
| 应用页 | `https://steamdb.info/app/<appid>/` |
| 时长图表 | `https://steamdb.info/app/<appid>/charts/` |

- 只在 `source = steam` 且 `sourceGameId` 是数字时显示。
- 用系统浏览器打开，不在应用内嵌网页、不抓取、不缓存其内容。
- SteamDB 数据不写入 `Game`、不参与统计、不参与同步。

## 8. 预览与报告

导入分两阶段：

1. **预览**（无写入）：新增 N、将更新 M、无变化 U、跳过 S（本地已删除 / 无 appid / 无名称），以及每个跳过的原因。
2. **执行**：逐项写入；单项失败不中断整体，最后给出报告。

```json
{
  "startedAt": "…",
  "finishedAt": "…",
  "added": 42,
  "updated": 7,
  "unchanged": 120,
  "skipped": [{"appId": "123", "reason": "deleted_locally"}],
  "failed": [{"appId": "456", "reason": "write_failed", "retryable": true}],
  "totalImportedSeconds": 123456
}
```

- 报告只保存在本地，不含 API Key、请求 URL 或原始响应。
- 预览只读取本地库并做纯映射，不写入数据库；用户在确认前取消不会产生任何操作。

## 9. 明确不支持

- 导入历史逐次会话（Steam 不提供）。
- 用 `playtime_forever` 生成"虚拟会话"或伪造播放日期。
- 推断"已完成"状态。
- 在导入阶段批量拉取 `appdetails`（按需，见 §6）。
- 抓取 SteamDB、成就、截图、好友、评论。
