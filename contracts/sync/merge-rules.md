# 合并规则

本文件是 `sync-protocol.md` §4 的完整版本，覆盖所有边界情况。`internal/domain/materialize.go` 是参考实现，`tests/fixtures/sync` 是跨端验收夹具。

## 1. 不变量

1. **本地优先**：任何同步结果都不得阻止用户继续写入；合并失败只影响同步状态。
2. **幂等**：同一 `opId` 应用任意次，状态与冲突记录都不再增加。
3. **顺序无关（跨设备）**：不同设备的操作以任意顺序到达，最终字段值相同。
4. **顺序有关（同设备）**：同一设备的操作必须按 `sequence` 升序应用，否则会产生临时错误状态（游标回退后才允许）。
5. **墓碑优先**：删除只有在更新的版本写入 `deletedAt: null` 时才被撤销。
6. **不丢字段**：客户端忽略未知字段但必须在后续 push 中保留它们。

## 2. 字段级合并

```text
apply(entity, field, incomingValue, incomingStamp):
  if entity 不存在:
      entity = defaults(entityType)
      entity.createdAt = op.createdAt
  if field 无本地版本:
      entity[field] = incomingValue; entity.versions[field] = incomingStamp
      return applied
  cmp = compare(incomingStamp, entity.versions[field])
  if cmp > 0:
      if concurrent && 值不同: conflict(local = 旧值, remote = 新值, winner = remote)
      entity[field] = incomingValue; entity.versions[field] = incomingStamp
      return applied
  if cmp < 0:
      if concurrent && 值不同: conflict(local = 现值, remote = 被拒值, winner = local)
      return kept_local
  return unchanged   // 完全相同的时间戳：同一操作重放
```

`concurrent(a,b) = a.counter == b.counter && a.deviceId != b.deviceId`

## 3. 场景

### 3.1 两台设备离线各新增一条会话

两个不同的 `entityId`，互不影响 → 合并后两条会话都在。夹具：`sync/two-device-offline-sessions.json`。

### 3.2 不同字段并发修改

A 改 `title`（counter 2），B 改 `rating`（counter 2）→ 两个字段各自应用，**不产生冲突**，因为冲突判定按字段而不是按行。

### 3.3 同一字段并发修改

A、B 都在 counter 3 改 `title`：

| deviceId | counter | 结果 |
| --- | --- | --- |
| `…a1` | 3 | `…b1`（字典序更大）胜出 |

落败值写入 `ConflictRecord{field:"title", localValue:…, remoteValue:…, winner:"local"|"remote"}`，`resolution` 初始为 `unresolved`。用户在设置中可选择 `keptLocal` / `keptRemote` / `merged`；选择后客户端生成一条新的 `update` 操作（新 counter），并把冲突标记为已解决。

### 3.4 因果覆盖（非并发）

A 在 counter 2 改标题，把操作同步给 B；B 看到后 counter 升到 3 再改标题 → B 的 `counter=3 > A 的 2`，直接覆盖，**不产生冲突**（B 的编辑基于 A 的结果）。

实现要点：`LogicalClock.observe` 在每次合并后把本机 counter 提升到 `max(本地, 已见)`，否则 B 的下一次写入会与 A 并发。

### 3.5 删除与旧更新

- A counter 5 删除游戏（`deletedAt` 版本 = `{A,5}`）。
- B 离线时 counter 4 改标题，之后才同步 → `title` 应用（无冲突，因为字段不同），但 `deletedAt` 仍是 `{A,5}` 且无人覆盖 → 游戏保持墓碑。
- 任何 `deletedAt` 版本更小的写入都不能复活记录。
- 恢复：用户执行"恢复"，客户端发 `update {"deletedAt": null}`，counter 必须大于 5。

### 3.6 删除不存在的实体

设备首次拉取时可能先收到 delete 而后收到该实体的 create（跨设备顺序）。即使从未见过实体，delete 也会创建一条只有 `deletedAt` 与默认值的墓碑记录，后续 create 的字段按版本合并，但墓碑保留。

### 3.7 重复投递

同一 `opId` 第二次出现 → `duplicate`，不写业务表，不产生冲突，游标不变（本就已推进）。

### 3.8 会话追加语义

会话是追加型数据：两台设备各自 `create` 不同 `entityId` 的会话，天然合并。没有任何"整表替换"操作，所以离线新增永远不会互相覆盖。

### 3.9 `gameId` 指向已删除游戏

会话保留（不级联删除），统计时排除；UI 在游戏被恢复后重新显示这些会话。`gameId` 被修改为另一个游戏时按普通字段合并。

### 3.10 未知字段

新版本客户端写入的字段在旧客户端上未知 → 旧客户端保存在原始 payload 中，下次 push 原样带出；不参与 UI，也不参与统计。

## 4. 冲突记录

```json
{
  "id": "…",
  "entityType": "game",
  "entityId": "…",
  "field": "title",
  "localValue": "\"Hades\"",
  "remoteValue": "\"Hades II\"",
  "winner": "local",
  "localVersion": {"deviceId": "…a1", "counter": 3},
  "remoteVersion": {"deviceId": "…b1", "counter": 3},
  "resolution": "unresolved",
  "createdAt": "2026-02-01T09:00:00Z"
}
```

规则：

- `localValue` 是远端操作应用**前**本地持有的值；`remoteValue` 是远端携带的值。字段缺失时值为 `null`。
- 冲突只在"值确实不同"时记录；相同值不打扰用户。
- 冲突只存本地，不上传，不进入统计。
- 已解决冲突保留 30 天后可清理；未解决冲突永久保留直到用户处理。

## 5. 墓碑压缩

- 墓碑在所有已知设备都确认（各自游标 ≥ 该操作序号）且超过保留期（默认 180 天）后才允许从操作日志压缩。
- 压缩只在服务端执行，且必须先写入含墓碑的快照。
- 客户端本地永远保留墓碑直到收到含"墓碑已压缩"标记的快照。
