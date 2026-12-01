# 跨平台测试夹具

这些 JSON 文件是 macOS、HarmonyOS 与 Go 服务端共同的验收数据。客户端测试**读取同一批字节**，不允许各自维护副本。

```text
tests/fixtures/
  domain/      完整实体（Game / PlaySession），用于校验与序列化往返
  sync/        变更操作场景与期望结果，用于合并算法
  stats/       统计数据集与期望数字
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

## 修改夹具

夹具由生成器产生，不要手改：

```bash
go run tests/fixtures/gen/main.go
go test ./...
```

提交前必须让三端测试都通过；Swift/ArkTS 测试位于各自客户端工程内。
