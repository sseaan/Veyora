# 架构

```text
apps/macos (Swift/SwiftUI)      apps/harmonyos (ArkTS/ArkUI)
        │                                │
        │  SQLite + ChangeOperation log   │  RelationalStore + op log
        └──────────────┬─────────────────┘
                       │  SyncTransport
        ┌──────────────┼────────────────────┐
        │              │                    │
  HTTP v1         S3 (encrypted)      WebDAV (encrypted)
        │              │                    │
 services/sync-server  └──── /contracts ────┘
   (Go + SQLite)          shared schemas, merge rules,
                          file format, fixtures
```

## 分层

| 层 | 位置 | 职责 |
| --- | --- | --- |
| 契约 | `/contracts` | 字段、枚举、顺序规则、错误码；不得与实现分叉 |
| 参考实现 | `internal/domain`, `internal/stats`, `internal/syncfile`, `internal/steam` | 纯逻辑：校验、合并、统计、加密封装、Steam 映射；三端测试的基准 |
| 服务端 | `services/sync-server` | 认证、幂等操作日志、游标、设备管理 |
| 客户端 | `apps/macos`, `apps/harmonyos` | 本地库、UI、导入、传输适配器、安全存储 |
| 验收数据 | `tests/fixtures` | 跨平台共享的合并与统计夹具 |

## 数据流（一次会话录入）

```text
用户提交
  → 本地事务
      ├─ play_sessions 行
      ├─ change_operations 行（含 fieldVersions）
      └─ sync_state（本地游标、待上传序号）
  → UI 立即刷新（不等待网络）
  → 2 秒防抖后触发同步
      → push 未上传操作（按 opId 幂等）
      → pull 游标之后的操作
      → 逐条合并（字段级）
      → 每批提交后推进游标
```

## 关键设计取舍

1. **操作日志而非整行同步**：离线新增天然合并，冲突按字段解决，不需要服务端做业务合并。
2. **每设备独立序号 + 向量游标**：不需要中心分配顺序，三种后端可共用同一套语义。
3. **客户端生成 UUID**：离线可用，服务端不参与标识生成。
4. **导入时长与本地会话分离**：Steam 累计时长永远不会伪造日期、热力图或连续天数。
5. **墓碑而非物理删除**：可恢复，且旧设备不会复活已删除数据。
6. **客户端加密只用于文件后端**：Go 服务依赖 HTTPS + 令牌；S3/WebDAV 依赖用户同步口令。
7. **未知字段保留**：`EntityRecord` 保存原始 JSON，跨版本升级不丢数据。

## 当前状态

| 阶段 | 状态 |
| --- | --- |
| 1 协议与领域模型 | 完成 |
| 2 Go 自部署服务 | 完成 |
| 3 macOS 客户端 | 完成 |
| 4 HarmonyOS 客户端 | 完成 |
| 5 S3/WebDAV 与加密 | 完成 |
| 6 Steam 导入 | 完成 |
| 7 统计与跨端体验 | 完成 |
| 8 稳定性与发布 | 完成 |

## 统计仪表盘

```text
本地库（去重后的 games + 未删除 sessions）
  └─ Statistics / Statistics.ets（与 internal/stats 对齐）
       ├─ 汇总、区间、阶段对比、趋势、热力图、连续天数
       ├─ 排行、平台、状态、标签/类型/年份、backlog 序列
       └─ StatsDashboard：一次计算、整块缓存（区间/粒度变化才重算）
```

- 区间预设两端一致：近 7/30/90 天、本月、今年、全部；趋势粒度 日/周/月。
- 大范围保护：日粒度 >120 天自动按周、周粒度 >3000 天按月、趋势最多 4000 天；
  热力图窗口固定最近 371 天；所有截断都以可读提示展示，不静默改数字。
- 大数据量：统计只在数据或区间变化时计算一次；排行与分组分页展开；
  统计查询依赖 `(game_id)`、`(played_on)`、`(deleted_at)` 索引。
- 空状态按契约区分：无游戏、只有导入时长、区间无会话、单日数据。
- 当前没有按日聚合表：以现有数据规模（个人库）单次计算即可；2 万条会话以上再引入聚合表。

## Steam 导入与艺术图

```text
Steam Web API ──GetPlayerSummaries/GetOwnedGames──┐
                                                  ├─ SteamMapping（纯函数，三端对齐）
Steam Store API ──appdetails（按需）──────────────┘
        │
        ├─ 导入：预览（不写入）→ 逐项 create/update（走正常操作日志）→ 报告
        ├─ 元数据：详情页按需拉取，7 天缓存，只更新 genres/releaseYear/coverURL
        └─ 外链：SteamDB（只跳转，不抓取）

SteamGridDB API（可选）──games/steam + grids/heroes──> coverArtURL / heroArtURL
```

关键点：

1. **凭据只在本机**：Steam API Key 与 SteamGridDB Key 分别存 Keychain / Asset Store，不进数据库、
   同步对象、日志或报告；SteamID 存在本地设置表。
2. **导入幂等**：去重键 `steam:<appid>`；用户删掉的游戏不会复活；第二次导入只产生 `unchanged`。
3. **标题保护**：本机 `steam_title_at_import` 标记上一次导入写入的标题；标记缺失（旧数据/新设备）
   时按“保护用户标题”处理，绝不覆盖。
4. **用户字段不可写**：状态、评分、标签、备注、日期、艺术图覆盖字段导入永不触碰；每次实际变化都
   是普通 `update` 操作，跨设备按字段合并。
5. **元数据按需**：导入阶段不请求 `appdetails`；详情页首次打开或手动刷新时拉取，只写
   `genres`/`releaseYear`/`coverURL`，空结果不覆盖已有值。
6. **SteamDB 只做外链**：没有公开 API，抓取页面违反其条款；应用只提供 `steamdb.info/app/<id>/` 链接。
7. **SteamGridDB 可选**：没有 Key 时完全使用 Steam 官方图；选择结果写入
   `coverArtURL`/`heroArtURL`/`artworkAttribution`/`artworkSourceURL` 并随同步数据同步。
   只使用文档化端点、24h 内存缓存、300ms 串行间隔、429 退避，不批量预取、不下载素材。

## 发布与运维

首版为 **0.1.0**，没有托管后端、公开注册或遥测。

| 主题 | 规则 | 文档 |
| --- | --- | --- |
| 隐私与网络出口 | 本地优先；只有同步、Steam、SteamGridDB 会出网；凭据只在安全存储 | `docs/privacy.md` |
| 备份/恢复 | 本地库、同步后端、口令三者分开备份；卸载会删本地库 | `docs/backup.md` |
| 升级/回滚 | 客户端 schema 2、服务端 schema 1、协议 1；新库拒绝旧二进制 | `docs/release.md` |
| 自部署 | 令牌、TLS、备份、设备撤销 | `docs/deployment.md` |

兼容性底线：

- 客户端数据库版本高于当前应用时拒绝启动；服务端同理，绝不"尽力打开"。
- 同步操作里的未知字段原样保留；文件后端遇到更高 `format` 版本拒绝读取。
- 回滚需要旧二进制 + 升级前数据库备份；远端对象只增不改，不会因回滚损坏。
- 发布产物不包含 `.sign/`、数据库、令牌、API Key 或测试数据。

阶段 8 补充的自动化覆盖：

- macOS v1→v2 迁移保留记录/游标/outbox，并拒绝更高 schema。
- 文件后端离线写入失败不留下半写索引，重试后数据可被其他设备拉取。
- Steam Key 无效或资料私有时，预览失败且本地库、outbox 完全不变。
- Go 服务拒绝打开比二进制更新的数据库。

## 文件后端（S3 / WebDAV）

两种文件后端共用一套语义，只有“怎么读写一个对象”不同：

```text
FileSyncTransport                 （Swift / ArkTS 各一份，逻辑逐行对齐）
  ├─ SyncCrypto       PBKDF2-HMAC-SHA256 + AES-256-GCM，AAD = <prefix>/<path>
  ├─ FileManifest     变更块索引、快照索引、规范化 checksum、设备列表
  ├─ Snapshot         materialized 状态，用于新设备首同步
  └─ SyncObjectStore  head / read / write(condition)
        ├─ S3ObjectStore      SigV4 + If-Match / If-None-Match
        └─ WebDAVObjectStore  Basic auth + 条件 PUT + HEAD/GET 回退
```

关键点：

1. **manifest 是唯一可变对象**，写入走条件请求；写完立即回读比对 `revision`，因此即使服务器忽略
   `If-Match` 也不会静默覆盖（冲突会被检测并重试）。
2. **变更块只增不改**：路径由 `(deviceId, start, end)` 决定，重复上传会命中
   `412`，客户端校验已存在对象后跳过。
3. **checksum 不依赖 JSON 编码器**：见 `contracts/sync/sync-v1-file-format.md` §3.1 的规范化形式，
   由 `internal/syncfile` 生成夹具，Swift/ArkTS 必须复算出同一条十六进制串。
4. **快照只用于空库首同步**：本地已有任何游戏、会话或操作时，一律走块合并，避免覆盖离线数据。
5. **口令只在本机安全存储**：Keychain / Asset Store；新设备必须重新输入，忘记口令只能导出本地数据。
6. **每个对象独立 salt**：PBKDF2 默认 600000 次迭代，因此单个对象的解密有明显成本；客户端按
   `(iterations, salt, passphrase)` 做内存缓存（只在重复读取同一对象时命中）。未来若要提速，
   需要提升格式版本（manifest 主密钥 + HKDF 子钥），不能在 `sync-v1` 里偷改语义。

## macOS 客户端分层

```text
apps/macos/Sources/VeyoraCore          （可单测，无 SwiftUI 依赖）
  Domain/   模型、CivilDate、校验、字段级合并（与 internal/domain 对齐）
  Store/    SQLite、版本化迁移、操作日志、冲突
  Sync/     SyncTransport / HTTPTransport / SyncEngine / SyncBackends
  Sync/File/ 加密封装、manifest、S3 与 WebDAV 适配器、FileSyncTransport
  Security/ Keychain 凭据存储
  Stats/    与 internal/stats 对齐的统计实现
  Steam/    Steam Web/Store 客户端、导入映射、SteamGridDB 客户端
apps/macos/Sources/VeyoraApp           SwiftUI 界面
```

写入路径与契约一致：一次编辑 = 一个 SQLite 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
未知字段保存在 `games.extra_fields` / `play_sessions.extra_fields`，升级不丢数据。

测试：`swift test` 会读取 `/tests/fixtures` 的同一批 JSON，验证合并、统计、迁移、加密向量、manifest
checksum、Steam 映射/标题保护/元数据与 SteamGridDB 请求；`FileSyncTransportTests` 用内存对象存储跑双设备合并、并发写入、快照引导与口令错误；
`LiveServerTests` 在提供 `VEYORA_TEST_SERVER_URL` / `VEYORA_TEST_SERVER_TOKEN` 时对真实 Go 服务做协议往返。

## HarmonyOS 客户端分层

```text
apps/harmonyos/entry/src/main/ets
  domain/     CivilDate、版本戳、模型、校验、字段级合并、统计（与 internal/domain 对齐）
  data/       RDB schema/迁移、游戏/会话仓库、操作日志、设置与游标
  services/   HTTP 传输、Asset Store 凭据、同步引擎、冲突处理
  services/sync/file/ 加密封装、manifest、S3/WebDAV 适配器、FileSyncTransport
  services/steam/     Steam 客户端、导入映射/服务、SteamGridDB 客户端
  pages/      游戏库、详情、编辑、会话、时间线、统计、设置、全屏引导
  common/     主题 token、HDS 沉浸材质/标题栏、路由参数
```

写入路径与契约一致：一次编辑 = 一个 RDB 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
`ohosTest` 通过 rawfile 读取 `/tests/fixtures` 的同一批 JSON，在设备上验证合并、统计、加密向量、
manifest checksum、文件传输（内存对象存储）与 Steam 映射/元数据/艺术图链接。

UI 采用 `HdsNavigation` + `HdsTabs` 的悬浮底栏和沉浸标题栏；首次启动是全屏引导页，
完成后 `router.replaceUrl` 进入主页。
