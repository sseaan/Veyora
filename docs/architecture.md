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
| 参考实现 | `internal/domain`, `internal/stats` | 纯逻辑：校验、合并、统计；三端测试的基准 |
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
| 5 S3/WebDAV 与加密 | 未开始 |
| 6 Steam 导入 | 未开始 |
| 7 统计与跨端体验 | 未开始 |
| 8 稳定性与发布 | 未开始 |

## macOS 客户端分层

```text
apps/macos/Sources/VeyoraCore          （可单测，无 SwiftUI 依赖）
  Domain/   模型、CivilDate、校验、字段级合并（与 internal/domain 对齐）
  Store/    SQLite、版本化迁移、操作日志、冲突
  Sync/     SyncTransport / HTTPTransport / SyncEngine
  Security/ Keychain 凭据存储
  Stats/    与 internal/stats 对齐的统计实现
apps/macos/Sources/VeyoraApp           SwiftUI 界面
```

写入路径与契约一致：一次编辑 = 一个 SQLite 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
未知字段保存在 `games.extra_fields` / `play_sessions.extra_fields`，升级不丢数据。

测试：`swift test` 会读取 `/tests/fixtures` 的同一批 JSON，验证合并、统计与迁移行为；
`LiveServerTests` 在提供 `VEYORA_TEST_SERVER_URL` / `VEYORA_TEST_SERVER_TOKEN` 时对真实 Go 服务做协议往返。

## HarmonyOS 客户端分层

```text
apps/harmonyos/entry/src/main/ets
  domain/     CivilDate、版本戳、模型、校验、字段级合并、统计（与 internal/domain 对齐）
  data/       RDB schema/迁移、游戏/会话仓库、操作日志、设置与游标
  services/   HTTP 传输、Asset Store 令牌、同步引擎、冲突处理
  pages/      游戏库、详情、编辑、会话、时间线、统计、设置、全屏引导
  common/     主题 token、HDS 沉浸材质/标题栏、路由参数
```

写入路径与契约一致：一次编辑 = 一个 RDB 事务（业务行 + `change_operations` 行），
读取不经过网络；同步引擎按 `opId` 幂等推送、按向量游标拉取、每批提交后推进游标。
`ohosTest` 通过 rawfile 读取 `/tests/fixtures` 的同一批 JSON，在模拟器上验证合并与统计。

UI 采用 `HdsNavigation` + `HdsTabs` 的悬浮底栏和沉浸标题栏；首次启动是全屏引导页，
完成后 `router.replaceUrl` 进入主页。
