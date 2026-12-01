# SteamGridDB 艺术图（`artwork-v1`）

SteamGridDB（SGDB）**只是可选的封面/横幅来源**，不是元数据源，也不是必需依赖。
没有配置 API Key 时，客户端完全使用 Steam 官方图，功能不受影响。

## 1. 凭据

| 值 | 存放 | 是否同步 |
| --- | --- | --- |
| SGDB API Key | macOS Keychain / HarmonyOS Asset Store（`steamgriddb.apiKey`） | **绝不** |

- 用户在 SGDB 账号 Preferences → API 自行生成 Key，粘贴进客户端。
- Key 不进入数据库、日志、导出文件或同步对象；`401` 时提示 Key 无效并保留已选艺术图。
- 客户端不内置共享 Key，也不代理第三方请求。

## 2. 请求

```text
GET https://www.steamgriddb.com/api/v2/games/steam/<steamAppId>
Authorization: Bearer <API_KEY>

GET https://www.steamgriddb.com/api/v2/grids/game/<sgdbGameId>
    ?dimensions=600x900
    &types=static
    &mimes=image/png,image/jpeg
    &nsfw=false
    &styles=alternate,official,white_logo,no_logo

GET https://www.steamgriddb.com/api/v2/heroes/game/<sgdbGameId>
    ?types=static
    &mimes=image/png,image/jpeg
    &nsfw=false
```

- 响应形如 `{"success": true, "data": [{"id", "url", "thumb", "width", "height", "style", "mime", "author": {"name", "steam64"}}]}`。
- `url` 指向 `cdn*.steamgriddb.com`，可直接热链；`thumb` 用于选择器网格。
- 只使用上表中的**文档化端点**。不使用 `/api/public/asset/...` 等未文档化接口，也不抓取网页。
- `success=false` 或 `data` 为空 ⇒ 视为"没有可用艺术图"，回退 Steam 官方图，不算错误。

## 3. 字段映射（同步）

| 选择 | Game 字段 | 说明 |
| --- | --- | --- |
| 封面（600x900） | `coverArtURL` | 优先于 `coverURL`，用于卡片、书架、详情海报 |
| 横幅 | `heroArtURL` | 优先于派生的 `library_hero`，用于详情背景 |
| 归属 | `artworkAttribution` | `SteamGridDB · <author>`；无作者时 `SteamGridDB` |
| 资产页 | `artworkSourceURL` | `https://steamgriddb.com/grid/<id>` 或 `https://steamgriddb.com/hero/<id>` |

- 这四个字段是**用户字段**：Steam 导入永不写入，冲突按普通字段级合并解决。
- 恢复默认 = 把四个字段置为 `null`，重新使用 Steam 官方图。
- 图片本身不下载、不打包、不进入同步对象；同步的只是 URL 与归属。

## 4. 缓存与限流

- **按需**：只在游戏详情页打开或用户点击"更换艺术图"时请求；导入流程完全不调用 SGDB。
- 候选列表在内存中按 `(steamAppId, kind)` 缓存 **24 小时**，跨进程不持久化；选中结果通过 Game 字段持久化。
- 同一客户端的 SGDB 请求串行化，间隔 ≥ 300 ms；`429` 使用指数退避（1 s、3 s，最多 2 次），仍失败则提示稍后重试。
- 每次打开选择器最多 3 个请求（games + grids + heroes）；不做全库预取。

## 5. 错误与降级

| 情况 | 行为 |
| --- | --- |
| 未配置 Key | 详情页不显示"更换艺术图"，其余功能正常 |
| `401/403` | `artwork_invalid_key`：提示 Key 无效，不清除已选艺术图 |
| `429` | `artwork_rate_limited`：退避后重试，仍失败提示稍后再试 |
| 网络失败 | `artwork_offline`：保留当前图，可选择手动重试 |
| 图片 404 / 加载失败 | 视图回退到 Steam 官方图；不清空字段，便于 CDN 恢复后自动生效 |

## 6. 归属与条款

- 详情页显示"艺术图来自 SteamGridDB · 作者"，并链接资产页与 SteamGridDB 站点。
- 素材版权属于上传者与原厂；本应用只保存 URL，不复制、不转售、不打包分发。
- 使用 SGDB API 即表示接受其条款；客户端不绕过限流，不批量抓取。

## 7. 明确不做

- 用 SGDB 作为游戏名称、类型、发行年份等元数据来源。
- 上传、删除或修改 SGDB 素材。
- 在同步对象或导出文件中包含 API Key、原始响应或图片二进制。
