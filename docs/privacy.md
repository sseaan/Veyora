# 隐私与数据处理

Veyora 是本地优先的个人工具：没有账号体系、没有遥测、没有广告，也不会上传任何"使用统计"。

## 1. 数据存在哪里

| 数据 | macOS | HarmonyOS |
| --- | --- | --- |
| 游戏、会话、标签、统计 | 本地 SQLite：`~/Library/Application Support/Veyora/veyora.db` | 应用沙箱内的系统关系型数据库 |
| 同步令牌、Steam API Key、S3 Secret、WebDAV 密码、同步口令 | Keychain（service `dev.veyora.app`） | Asset Store |
| 设备 ID / SteamID / 同步设置 | 本地 SQLite `settings` 表 | 本地 RDB `settings` 表 |

上述本地数据不会因为"使用应用"而离开设备；只有用户主动配置并触发同步、导入或艺术图查询时才产生网络请求。

## 2. 什么会离开设备

| 目标 | 发送内容 | 加密/传输 | 说明 |
| --- | --- | --- | --- |
| 自部署 Go 服务 | 变更操作、设备 ID/名称/平台、令牌 | HTTPS（令牌 Bearer） | 服务端保存结构化操作日志，**没有端到端加密**；安全边界是 HTTPS + 令牌 + 服务器本身 |
| S3 / WebDAV | 加密后的变更块、manifest、快照 | AES-256-GCM，密钥由同步口令派生 | 口令不上传、不写入对象、不参与同步；远端只看到密文与对象路径 |
| Steam Web API | SteamID、API Key、appid | HTTPS 查询参数 | 仅在验证凭据、导入游戏库时；Key 不写入数据库或日志 |
| Steam Store API | appid | HTTPS | 打开详情页或手动刷新元数据时按需请求 |
| SteamGridDB（可选） | API Key、Steam appid、所选图片 URL | HTTPS Bearer | 仅当用户配置 Key 并主动更换艺术图；只保存 URL 与作者 |
| SteamDB | 无 | 系统浏览器外链 | 不抓取网页、不发送应用数据 |

应用不接入任何崩溃上报、行为分析或广告 SDK。

## 3. 凭据与日志

- 所有密钥/口令只存平台安全存储；不进入数据库、导出文件、同步对象或崩溃日志。
- 日志（macOS `OSLog` / HarmonyOS `hilog`）只记录同步阶段、错误码、设备 ID 与操作数量；
  不记录 payload、请求体、令牌、API Key、S3 Secret、WebDAV 密码或同步口令。
- 错误提示只包含可读原因与状态码；不包含完整请求 URL（避免泄漏 API Key 查询参数）。
- Steam 导入报告、冲突记录只保存在本机。

## 4. 删除与导出

- "删除游戏/会话"是**墓碑**：本机立即隐藏，并通过同步传播到其他设备；远端仍保留操作日志。
- 断开同步不会删除本地数据；只清除本机保存的同步凭据。
- 卸载 macOS App 或 HarmonyOS 应用会删除本地数据库。卸载前请确认已同步或已备份
  （见 `docs/backup.md`）。
- 远端数据由用户自行管理：Go 服务数据目录、S3 前缀或 WebDAV 目录都由用户删除；
  应用不会替用户清理远端历史对象。

## 5. 第三方声明

- Steam、SteamDB、SteamGridDB 是各自所有者的服务，与 Veyora 无隶属关系。
- SteamGridDB 艺术图版权归上传者/原厂，应用只保存链接并标注作者，不复制、不转售、不打包分发。
- 使用这些服务意味着同时接受其服务条款与隐私政策；Veyora 不绕过其限流或访问控制。

## 6. 同步口令丢失

同步口令只用于解密 S3/WebDAV 远端对象，**不上传、无法找回**：

- 忘记口令不会影响本地数据，但应用无法再解密已有远端对象；
- 需要重新设置一个同步目标（或删除远端旧数据后重新初始化）；
- 请在首次设置时与备份分开保存口令，并明确告知自己"遗失不可恢复"。
