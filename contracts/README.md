# Veyora Contracts（v1）

本目录是 macOS 与 HarmonyOS 客户端、Go 同步服务和 S3/WebDAV 文件格式之间的**唯一契约**。任何实现都不得偏离这里定义的字段名、顺序规则和错误码。

| 文件 | 内容 |
| --- | --- |
| `common.schema.json` | UUID、civil date、RFC 3339 时间戳、`VersionStamp`、`SyncCursor`、错误码 |
| `domain/game.schema.json` | `Game` 完整记录 |
| `domain/play-session.schema.json` | `PlaySession` 完整记录 |
| `sync/change-operation.schema.json` | 变更操作（同步最小单位） |
| `sync/sync.schema.json` | push / pull / status 的请求与响应信封 |
| `sync/device.schema.json` | 设备注册 |
| `sync/conflict-record.schema.json` | 冲突记录（仅本地） |
| `sync/sync-protocol.md` | 同步语义、HTTP 接口、错误契约 |
| `sync/merge-rules.md` | 字段级合并与所有边界情况 |
| `sync/sync-v1-file-format.md` | S3/WebDAV 对象布局、加密封装、manifest 规范化、后端切换 |
| `sync/statistics.md` | 统计口径与排除规则 |
| `steam/import-mapping.md` | Steam 凭据、字段映射、按需元数据、合并、预览/报告与 SteamDB 外链 |
| `artwork/steamgriddb.md` | SteamGridDB 艺术图来源、字段归属、缓存/限流与降级 |

## 关键约定

1. **字段名大小写敏感**，采用 lowerCamelCase。唯一例外是 `coverURL`（与产品数据模型一致）。
2. **日期是民用日期**（`YYYY-MM-DD`），不带时区；**时间戳是 UTC 瞬时**（`...Z`）。
3. **`fieldVersions` 的键必须对应 payload 的键**；`deletedAt` 也是一等字段。
4. **`delete` 操作没有 payload**：墓碑值与版本由 `op.createdAt` / `op.sequence` 隐式给出。
5. **统计只使用未删除记录**，导入时长不参与任何日期维度。
6. **服务端不生成业务数据**，只保存与分发操作。

## 版本策略

- `schemaVersion` 目前固定为 `1`。破坏性变更必须提升主版本并在 `/docs/migration-*.md` 记录。
- 新增可选字段属于兼容变更：旧客户端忽略并原样保留（`EntityRecord` 使用原始 JSON 保存未知字段）。
- 枚举新增值同样视为兼容变更，但客户端必须把未知值原样显示为原始字符串而不是崩溃。
- 文件后端路径带版本（`manifest.v1.enc`、`format: "sync-v1"`）。读取方遇到更高版本必须拒绝并给出可读错误。

## 验证方式

- 共享夹具在 `/tests/fixtures`，由 Go、Swift 与 ArkTS 测试共同读取。
- Go 参考实现：`internal/domain`（模型、校验、合并）、`internal/stats`（统计）、
  `internal/syncfile`（加密对象封装、manifest 规范化与 checksum）、
  `internal/steam`（Steam 导入映射、标题保护与元数据合并）。
- 文件后端夹具：`tests/fixtures/file-sync/`，Swift 与 ArkTS 必须逐字节复现其中的密文与 checksum。
- Steam 夹具：`tests/fixtures/steam/`，两端必须得到与 Go 参考实现相同的导入决策与元数据合并结果。
- 重新生成夹具：`go run tests/fixtures/gen/main.go`。
