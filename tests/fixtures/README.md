# 跨平台测试夹具

这些 JSON 文件是 macOS、HarmonyOS 与 Go 服务端共同的验收数据。客户端测试**读取同一批字节**，不允许各自维护副本。

```text
tests/fixtures/
  domain/      完整实体（Game / PlaySession），用于校验与序列化往返
  sync/        变更操作场景与期望结果，用于合并算法
  stats/       统计数据集与期望数字
  file-sync/   sync-v1 加密对象、manifest 与快照（S3 / WebDAV）
  steam/       Steam API 响应、导入决策与元数据合并夹具
  gen/main.go  生成器（go run tests/fixtures/gen/main.go）
```

## `domain/*.json`

完整记录，字段与 `/contracts` 中的 schema 一致。测试要求：

1. 能严格解码（未知字段报错）；
2. 通过领域校验；
3. 序列化后再解码得到相同值。

## `sync/*.json`

```json
{
  "name": "concurrent-same-field",
  "description": "人类可读的场景说明",
  "schemaVersion": 1,
  "devices": {"A": "<deviceId>", "B": "<deviceId>"},
  "operations": [ /* ChangeOperation[] */ ],
  "deliveryOrders": [[0, 1, 2], [0, 2, 1]],
  "expected": {
    "games": {"total": 1, "live": 1},
    "sessions": {"total": 2, "live": 2},
    "conflictCount": 1,
    "duplicates": 0,
    "conflicts": [{"entityId": "…", "field": "title", "losingValue": "Hades (A)"}],
    "fields": {"<entityId>": {"title": "Hades (B)", "rating": 8.5, "deleted": false, "durationSeconds": 2700}},
    "cursor": {"<deviceId>": 2}
  }
}
```

规则：

- `deliveryOrders` 给出必须收敛到同一状态的投递顺序；省略时按文档顺序。
- `expected.conflicts[].losingValue` 是**落败**的值（不是固定 local/remote，取决于投递顺序）。
- `expected.fields` 只断言列出的键，未列出的不检查。
- `duplicates` 统计因 `opId` 重复而被跳过的操作数。
- 场景中的操作不要求序号连续（夹具是片段，不是完整设备历史）。

## `stats/*.json`

`dataset.json` 为完整输入（`{"games": [...], "sessions": [...]}`），`expected.json` 为期望值：

- `today`：计算连续天数时使用的"今天"（固定值，保证可复现）。
- `summary`、`trendDay`、`trendMonth`、`heatmap`、`streaks`、`ranking`、
  `recentlyPlayed`、`platformRanking`、`tagGroups`、`genreGroups`、
  `releaseYearGroups`、`statusDistribution`、`periodComparison`、
  `backlogSeries`、`emptyState`。
- 浮点比较容差 `1e-9`。

## `file-sync/*.json`

S3 / WebDAV 后端的共享裁决数据，见 `contracts/sync/sync-v1-file-format.md`：

- `vectors.json`：加密对象向量。每个 case 给出 `passphrase`、`prefix`、`path`、
  `iterations`、`saltHex`、`nonceHex`、明文、明文 `sha256`、完整 `envelopeHex`
  以及一个被篡改的 `tamperedEnvelopeHex`。客户端必须能用同样的输入**逐字节复现**
  `envelopeHex`，并且解密失败必须映射为 `decryption_failed`。
  `iterations` 用 12000 而不是生产值 600000，只为让测试更快。
- `manifest.json`：一份合法 manifest，`checksum` 按 §3.1 的规范化形式计算。
  客户端必须能复算 checksum；`manifest.tampered.json` 只多 +1 `revision`，
  校验必须失败（`integrity_failed`）。
- `snapshot.json`：快照明文，含一条墓碑会话。客户端导入测试必须保留墓碑，
  且不生成新的本地操作。

## `steam/*.json`

Steam 与 SteamGridDB 相关夹具：

- `owned-games.json` / `player-summary.json` / `appdetails.json`：原始 Web API / Store API 响应，
  客户端解析测试使用；`appdetails` 含一个 `success:false` 条目。
- `decisions.json`：每个 case 给出本地现状（`existing`，可为 null）、导入值（`imported`）与期望决策
  （`action`、是否写入哪些字段、标题与平台）。必须覆盖：新建、标题未被改动、用户改过标题（标记不匹配）、
  本地已删除、时长/封面变化、平台列表缺少 Steam。
- `metadata.json`：`appdetails` 期望提取结果与合并结果；日期包含英文与本地化写法，空结果不得覆盖已有值。

`internal/steam` 是参考实现，Swift/ArkTS 测试读取同一批 JSON。

## 修改夹具

夹具由生成器产生，不要手改：

```bash
go run tests/fixtures/gen/main.go
go test ./...
```

提交前必须让三端测试都通过；Swift/ArkTS 测试位于各自客户端工程内。
