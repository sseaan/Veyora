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
| 参考实现 | `internal/domain`, `internal/stats`, `internal/syncfile` | 纯逻辑：校验、合并、统计、加密封装与 manifest 规范化；三端测试的基准 |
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
| 6 Steam 导入 | 未开始 |
| 7 统计与跨端体验 | 未开始 |
| 8 稳定性与发布 | 未开始 |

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
apps/macos/Sources/VeyoraApp           SwiftUI 界面
```

写入路径与契约一致：一次编辑 = 一个 SQLite 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
未知字段保存在 `games.extra_fields` / `play_sessions.extra_fields`，升级不丢数据。

测试：`swift test` 会读取 `/tests/fixtures` 的同一批 JSON，验证合并、统计、迁移、加密向量与 manifest
checksum；`FileSyncTransportTests` 用内存对象存储跑双设备合并、并发写入、快照引导与口令错误；
`LiveServerTests` 在提供 `VEYORA_TEST_SERVER_URL` / `VEYORA_TEST_SERVER_TOKEN` 时对真实 Go 服务做协议往返。

## HarmonyOS 客户端分层

```text
apps/harmonyos/entry/src/main/ets
  domain/     CivilDate、版本戳、模型、校验、字段级合并、统计（与 internal/domain 对齐）
  data/       RDB schema/迁移、游戏/会话仓库、操作日志、设置与游标
  services/   HTTP 传输、Asset Store 凭据、同步引擎、冲突处理
  services/sync/file/ 加密封装、manifest、S3/WebDAV 适配器、FileSyncTransport
  pages/      游戏库、详情、编辑、会话、时间线、统计、设置、全屏引导
  common/     主题 token、HDS 沉浸材质/标题栏、路由参数
```

写入路径与契约一致：一次编辑 = 一个 RDB 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
`ohosTest` 通过 rawfile 读取 `/tests/fixtures` 的同一批 JSON，在设备上验证合并、统计、加密向量、
manifest checksum 与文件传输（内存对象存储）。

UI 采用 `HdsNavigation` + `HdsTabs` 的悬浮底栏和沉浸标题栏；首次启动是全屏引导页，
完成后 `router.replaceUrl` 进入主页。
