# Veyora 同步协议（schema v1）

本文档是三种后端（Go 自部署服务、S3 兼容存储、WebDAV）共同遵守的语义契约。任何后端都不得为了实现方便而修改这里定义的规则；测试夹具 `/tests/fixtures/sync` 是这些规则的唯一裁决者。

## 1. 模型

同步的基本单位是**操作**（`ChangeOperation`），不是行状态。

```text
编写操作 → 本地事务（业务表 + 操作日志 + 游标）→ 立即返回 UI
                                   ↓（防抖 / 启动 / 回前台）
                              上传 → 拉取 → 合并 → 推进游标
```

- 每个实体（`game`、`playSession`）的每次写入都产生一条操作。
- 操作由客户端生成，包含全局唯一的幂等键 `opId`。
- 服务端不生成业务数据，只保存并分发操作日志。
- 冲突按**字段**解决，因此两设备修改不同字段时可以同时生效。

## 2. 标识与顺序

| 概念 | 规则 |
| --- | --- |
| `deviceId` | 安装时生成一次的 UUID v4（小写），永不复用 |
| `sequence` | 每个设备自行维护，从 1 开始严格递增，不跳号、不复用 |
| `opId` | 每条操作一个 UUID v4，幂等键 |
| `VersionStamp` | `{deviceId, counter}`；`counter` 是该设备逻辑时钟的一次 tick |

**游标**是向量：`{ "<deviceId>": <已应用的最大 sequence> }`。因为每个设备只写自己的序号流，游标不需要中心分配顺序，HTTP、S3、WebDAV 可以完全共用。

### 版本比较（必须完全一致）

```text
compare(a, b):
  a.counter > b.counter  → a 更新
  a.counter < b.counter  → b 更新
  a.counter == b.counter:
      a.deviceId > b.deviceId (按字节比较小写 UUID 字符串) → a 更新
      否则 b 更新
```

- `counter` 相等而 `deviceId` 不同 ⇒ 两条编辑**并发**。胜出方按上面的顺序确定，落败值写入 `ConflictRecord`。
- 客户端在合并远端操作后调用 `clock.observe(stamp)`，保证本地下一次写入的 `counter` 严格大于已见值。

## 3. 操作类型

| operation | payload | fieldVersions | 语义 |
| --- | --- | --- | --- |
| `create` | 完整业务字段（游戏：`title`/`source`/`status`/`platformNames`；会话：`gameId`/`playedOn`/`durationSeconds`） | 每个 payload 字段一条 | 创建；若本地已有更早的同 id 记录则按字段合并 |
| `update` | 仅变更字段 | 仅变更字段 | 字段级合并；显式 `null` 表示清空可选字段 |
| `delete` | 空对象 | 空对象 | 墓碑。`deletedAt = op.createdAt`，其版本为 `{op.deviceId, op.sequence}` |

`payload` 与 `fieldVersions` 的键必须一一对应，且 `fieldVersions[k].deviceId == op.deviceId`、`fieldVersions[k].counter <= op.sequence`。服务端用这些规则拒绝伪造或半写的操作。

本版本不认识的字段必须**接受并原样保存**（前向兼容）：新客户端写入的字段在旧客户端上不参与 UI 和统计，但会在下次 push 时原样带回。已知字段仍按 schema 严格校验。

### 恢复删除

恢复不是独立操作，而是 `update` 携带 `{"deletedAt": null}` 与新的版本戳。由于删除也占用一次逻辑 tick，旧设备的更新（counter 更小）不会复活记录，满足"墓碑不被旧数据错误复活"。

## 4. 合并算法（客户端）

对每条操作、每个 payload 字段：

```text
existing = 本地字段值（可能不存在）
stamp    = 本地字段版本（可能不存在）

if 本地没有该字段的版本: 直接采用远端值
elif compare(remote, local) > 0: 采用远端值
     if concurrent(remote, local) && 值不同: 记录 Conflict(winner=remote)
else: 保留本地值
     if concurrent(remote, local) && 值不同: 记录 Conflict(winner=local)
```

- 合并是幂等的：同一 `opId` 重复投递返回 `duplicate`，不产生任何副作用。
- 合并顺序无关：同一设备内的操作必须按 `sequence` 升序应用；不同设备的操作可以任意交错，最终状态相同（可交换性由字段级比较保证）。
- `createdAt` 取最小值，`updatedAt` 取最大值。

完整规则与边界情况见 `merge-rules.md`。

## 5. HTTP 接口（Go 自部署服务）

所有请求与响应均为 `application/json; charset=utf-8`，认证头：

```http
Authorization: Bearer <personal-instance-token>
```

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| `GET` | `/v1/health` | 无需认证。返回 `{"status":"ok","schemaVersion":1}` |
| `POST` | `/v1/devices/register` | 注册/更新设备，body 为 `Device` |
| `POST` | `/v1/devices/revoke` | `{"deviceId": "..."}`，撤销后该设备推送会被拒绝 |
| `GET` | `/v1/sync/status` | 返回 `statusResponse` |
| `POST` | `/v1/sync/push` | body 为 `pushRequest`，返回 `pushResponse` |
| `POST` | `/v1/sync/pull` | body 为 `pullRequest`，返回 `pullResponse` |

### push 语义

1. 整批校验（schema、作者一致、序号严格递增、`opId` 唯一、payload 合法）。
2. 校验通过后，逐条按 `opId` 去重：已存在则计入 `duplicates`。
3. 已存在且内容不同 ⇒ 视为同一 `opId` 的不同内容，返回 `409 conflict`（`opId` 被复用属客户端 bug）。
4. 新操作为同一 `deviceId` 追加；若 `sequence` 与已有记录冲突（例如两台设备共用了 deviceId），返回 `409 sequence_conflict`，该操作进入 `rejected`。
5. 服务端为每条接受的操作分配全局自增 `serverSequence`，仅用于服务端排序与分页，不进入客户端游标。
6. 返回 `cursor` 为服务端当前各设备最大序号。

批量上限默认 1000 条，超出返回 `413 batch_too_large`。

### pull 语义

1. 请求携带客户端游标 `cursor`（缺省视为全 0）。
2. 服务端按 `(serverSequence)` 升序返回 `sequence > cursor[deviceId]` 的操作，最多 `limit` 条（默认 500，最大 5000）。
3. 默认排除请求设备自己的操作；`includeOwn=true` 用于新设备恢复。
4. `hasMore=true` 时客户端必须立即继续拉取，直到 `false`。
5. 响应中的 `resume` 是不透明的传输续传标记（服务端内部序号），只用于让下一次拉取跳过已返回的行。它是优化：丢弃 `resume` 仍然是正确的，只是首次拉取会多扫描一些行。
5. 客户端**先本地提交整批，再持久化新游标**；崩溃后重放同一批是安全的（幂等）。

## 6. 错误契约

错误体固定为：

```json
{ "code": "validation_failed", "message": "title: required", "fields": {"title": "required"}, "retryable": false }
```

| HTTP | code | 可重试 |
| --- | --- | --- |
| 400 | `invalid_request` / `validation_failed` | 否 |
| 401 | `unauthorized` | 否 |
| 403 | `forbidden` | 否 |
| 404 | `not_found` | 否 |
| 409 | `conflict` / `sequence_conflict` / `precondition_failed` | 否 |
| 413 | `batch_too_large` | 否 |
| 422 | `schema_unsupported` | 否 |
| 429 | `rate_limited` | 是 |
| 500 | `internal_error` | 是 |
| 503 | `unavailable` | 是 |

客户端以 `code` 分支，不解析 `message`。所有失败都必须保留本地数据，只更新同步状态。

## 7. 触发同步

客户端在以下事件后触发：应用启动、回到前台、网络恢复、本地写入后 2 秒防抖、用户手动下拉。同步失败只记录 `lastError` 与退避时间，不阻塞本地写入。

## 8. 设备管理

- 服务端保存 `device` 记录与撤销状态；撤销设备后其 push 返回 `403 forbidden`，pull 仍允许（便于迁移时读取历史）。
- 令牌为个人实例令牌，服务端只保存 `SHA-256` 哈希；`veyora-server token create` 生成并只显示一次。

## 9. 后端一致性要求

| 要求 | HTTP | S3 | WebDAV |
| --- | --- | --- | --- |
| 幂等上传 | `opId` 唯一约束 | 对象键含 `opId`，条件写入 | 临时文件 + ETag 校验 |
| 增量拉取 | `sequence > cursor` | 按设备块索引 | 按设备块索引 |
| 游标推进 | 响应 `cursor` | manifest 块索引 | manifest 块索引 |
| 断点续传 | `hasMore` + 游标 | 块文件追加 | 块文件追加 |
| 冲突可恢复 | 客户端 `ConflictRecord` | 同左 | 同左 |

S3/WebDAV 的对象布局与加密封装见 `sync-v1-file-format.md`。
