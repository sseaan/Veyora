# `sync-v1` 文件格式（S3 / WebDAV）

文件后端不运行 Veyora 服务端，因此远端结构必须自己描述：设备列表、变更块索引、快照索引和校验信息全部放在一个 manifest 里。所有对象在上传前做客户端加密。

## 1. 远端布局

```text
<prefix>/
  manifest.v1.enc                      ← 唯一可变入口，条件写入
  changes/
    <device-id>/
      0000000001-0000000500.json.enc   ← 追加写入，覆盖区间不重叠
      0000000501-0000001000.json.enc
  snapshots/
    <snapshot-id>.json.enc             ← 只读，写入后不再修改
```

- `<device-id>` 为小写 UUID；`<start>-<end>` 为 10 位零填充十进制，保证字典序等于数值序。
- 块文件是只增不改的：一个区间写成功后永不重写。区间大小默认 500 条操作，可通过设置调整（100–5000）。
- 快照每 N 个块（默认 20）生成一次，用于缩短新设备首次同步时间。

## 2. 对象封装（加密）

存在两种对象：明文 JSON（仅在内存中）与加密对象（落盘）。加密对象是二进制：

```text
byte 0         : format version (0x01)
byte 1         : kdf id (0x01 = PBKDF2-HMAC-SHA256)
byte 2         : aead id (0x01 = AES-256-GCM)
byte 3         : reserved (0x00)
bytes 4..7     : uint32 big-endian salt length (always 16)
bytes 8..11    : uint32 big-endian nonce length (always 12)
bytes 12..15   : uint32 big-endian tag length (always 16)
bytes 16..19   : uint32 big-endian PBKDF2 iterations
bytes 20..     : salt || nonce || ciphertext || tag
```

- 每个对象独立随机 salt（16 字节）与 nonce（12 字节），**绝不重复使用 nonce**。
- 密钥 = `PBKDF2-HMAC-SHA256(passphrase, salt, iterations, 32 bytes)`，写入时 iteration 固定为 600000，未来提升迭代次数只需写更大的值，旧对象仍按自身记录的次数解密。
  读取方必须拒绝 `iteration < 10000` 或 `> 5000000` 的对象（防止远端诱导超长计算），并对 `kdf id`/`aead id`/`version` 不认识的对象返回 `schema_unsupported`。
- 附加认证数据（AAD）= `<prefix>/<对象相对路径>`，两侧去重斜杠统一为单个 `/`，例如 `veyora-sync/changes/<device>/0000000001-0000000500.json.enc`。这样重命名或移动对象会导致解密失败，防止块被张冠李戴。
- 派生密钥昂贵：客户端可以按 `(kdf, iterations, salt, passphrase)` 在**内存中**缓存派生结果（容量上限建议 64 条，进程退出即丢弃），不得把密钥或口令写入磁盘。
- 加密对象本身是二进制，S3/WebDAV 上传时使用 `Content-Type: application/octet-stream`，不做任何 base64 或换行包装。
- 口令不上传、不写入同步数据、不进入设备间自动同步；只有用户手动输入。

**口令丢失不可恢复。** 应用必须明确提示，并保留本地数据不变。

## 3. 清单（manifest）

`manifest.v1.enc` 解密后是：

```json
{
  "schemaVersion": 1,
  "format": "sync-v1",
  "prefix": "veyora-sync",
  "createdAt": "2026-02-01T09:00:00Z",
  "updatedAt": "2026-02-01T09:00:00Z",
  "revision": 42,
  "devices": [
    {"deviceId": "…", "displayName": "Sean 的 Mac", "platform": "macos", "lastSeenAt": "…"}
  ],
  "chunks": [
    {
      "deviceId": "…",
      "start": 1,
      "end": 500,
      "path": "changes/…/0000000001-0000000500.json.enc",
      "operationCount": 500,
      "maxSequence": 500,
      "sha256": "…"
    }
  ],
  "snapshots": [
    {"id": "…", "path": "snapshots/<id>.json.enc", "upTo": {"<deviceId>": 500}, "createdAt": "…", "sha256": "…"}
  ],
  "checksum": "<canonical manifest 的 sha256，十六进制小写>"
}
```

- `sha256` 是**解密后明文**的 SHA-256（十六进制小写），用于检测截断和错块。
- `checksum` 让读取方在解密后自检 manifest 完整性；写入时最后计算。
- `revision` 每次 manifest 成功写入后 +1，用于条件写入的乐观并发控制。

### 3.1 规范化形式（checksum 的输入）

三种语言的 JSON 编码器在 `<`、`&`、`/`、U+2028、非 ASCII 与键顺序上的行为不同，因此 checksum 不能直接对“各自的 JSON 输出”计算。checksum 的输入是下面的**规范化字节串**，用本文件与 `/tests/fixtures/file-sync/manifest.json` 作为唯一裁决：

```text
object   : "{" + 逗号连接的 "key":value + "}"      // key 按 UTF-8 字节序升序
array    : "[" + 逗号连接的 value + "]"
string   : 双引号包裹；只转义 " \ 以及 0x00–0x1F 控制字符（\n \r \t \b \f 用短形式，
           其余写作 \u00xx，小写十六进制）；非 ASCII、/、<、>、& 一律原样输出 UTF-8
number   : 非负整数十进制，无前导零、无 "+"、无小数点或指数
boolean  : true / false
null     : null
```

- 对象内字段固定按 key 升序输出，**不依赖源文件里的顺序**。
- 数组元素排序：`chunks` 按 `(deviceId, start)`，`snapshots` 按 `(createdAt, id)`，`devices` 按 `deviceId`，`upTo` 的 key 按 `deviceId`。空数组输出 `[]`。
- 参与 checksum 的字段就是 manifest 的全部字段，`checksum` 自身除外。
- 未知字段：读取方必须**接受**并在重写 manifest 时保留（放进同一规范化对象的末尾，按 key 排序），否则旧客户端会丢掉新客户端写入的索引。

参考实现：`internal/syncfile/manifest.go` 的 `Manifest.CanonicalJSON`；夹具生成器会写入一份含 `<`、`&`、`/`、引号和 emoji 设备名的 manifest 及其 checksum，客户端测试必须能复算出同一个值。

## 4. 条件写入与并发

两种文件后端共用同一套对象操作语义，客户端把差异封装在一个对象存储适配器后面：

```text
head(path)                -> { etag?, size } | null      // 是否存在
read(path)                -> { bytes, etag? }            // 不存在时返回 null
write(path, bytes, cond)  -> { etag? }                   // cond: none | ifAbsent | ifMatch(etag)
```

`write(..., ifAbsent)` 与 `write(..., ifMatch)` 在条件不满足时必须返回 `precondition_failed`，**不得**静默覆盖。所有写入都携带 `Content-Length`；写入后客户端用 `head` 校验长度（块/快照额外用 manifest 里的 `sha256` 校验明文）。

### S3（SigV4）

- 认证：AWS Signature Version 4，`AWS4-HMAC-SHA256`，凭据为 access key id + secret access key。
- 必须签名的头：`host`、`x-amz-date`、`x-amz-content-sha256`（请求体的 SHA-256 十六进制；GET/HEAD 用空串哈希 `e3b0c442…`）。
- 签名后的请求头：`Authorization`、`x-amz-date`、`x-amz-content-sha256`；`region` 为空时默认 `us-east-1`，service 固定 `s3`。
- 地址风格：endpoint 主机名以 `amazonaws.com` 结尾时使用虚拟主机风格 `<bucket>.<endpoint>/<prefix>/<path>`，其它 S3 兼容存储使用路径风格 `<endpoint>/<bucket>/<prefix>/<path>`。
- `PUT manifest.v1.enc` 使用 `If-Match: "<etag>"`（或 `If-None-Match: *` 首次创建）。收到 `412 Precondition Failed` 表示其他设备已更新：重新读取 → 合并索引 → 重试（最多 5 次）。
- 块与快照文件使用 `If-None-Match: *` 写入；返回 `412` 时说明其它设备已写同一块：`HEAD`/`GET` 校验已存在对象即可，**不覆盖**。如果凭据没有读取权限，则直接把该块视为已存在并跳过（区间不可变，冲突概率可忽略）。
- 分片上传仅在对象超过 8 MB 时使用；失败后重试整块，不做部分续传。
- 限流与 5xx 使用指数退避（400 ms、1.2 s、3.6 s，带抖动）重试 3 次，仍失败报 `unavailable`。

### WebDAV

- 认证：HTTP Basic（用户名 + 密码/应用密码）。
- 使用 `GET` 拿到 manifest 与其 `ETag`/`Last-Modified`；写入时带 `If-Match`（存在旧 ETag）或 `If-None-Match: *`。
- 块与快照：`PUT` 到最终路径并使用 `If-None-Match: *`；目标已存在（`412`）时用 `HEAD` 校验长度即可跳过。服务器拒绝条件头（`400`/`501`）时退化为 `HEAD` 检查存在性后 `PUT`。
- manifest 写入成功后 `HEAD` 校验长度；`PUT` 超时后允许一次 `GET` 复核 `revision`，避免把已成功的写入当成失败重放。
- 服务器不返回 `ETag` 时退化为：读 manifest → 等待随机 0–500 ms → 再读一次，若 `revision` 变化则重试；连续 3 次冲突后向用户报 `precondition_failed`，不覆盖。
- TLS 证书错误不做任何“忽略证书”降级。

## 5. 变更块内容

解密后的块就是协议中的 `ChangeBatch`：

```json
{
  "schemaVersion": 1,
  "deviceId": "…",
  "operations": [ /* ChangeOperation[]，按 sequence 升序 */ ]
}
```

- 一个块只包含一个设备的操作，区间与 manifest 记录一致。
- 块写入后 JSON 不得再变动；追加新操作只创建新区间。

## 6. 快照

```json
{
  "schemaVersion": 1,
  "format": "sync-v1",
  "snapshotId": "…",
  "createdAt": "…",
  "deviceId": "…",
  "cursor": {"<deviceId>": 500},
  "games": [ /* 完整 Game 记录，含 fieldVersions */ ],
  "sessions": [ /* 完整 PlaySession 记录，含 fieldVersions 与墓碑 */ ]
}
```

- 快照包含墓碑记录，否则新设备会复活已删除数据。
- 快照由客户端在本机合并结果之上生成（不是由对象存储生成）：本地 store 把当前 `games`/`play_sessions`（含 `fieldVersions`、`extra_fields`）序列化给传输层，传输层只负责加密与上传。
- 生成时机：写完新块后，如果不存在快照，或最新快照的 `upTo` 之后又追加了不少于 20 个块，则生成一份新快照。
- 快照只读；新快照写入新文件，manifest 指向最新 3 份，更早的索引从 manifest 移除（对象本身不删除，便于回滚）。
- **导入条件**：本地库完全为空（没有游戏、会话、操作日志与已应用操作）时，新设备才使用快照；否则一律走“manifest + 块”合并，避免快照覆盖本地离线数据。
- 导入快照时整批写入实体并直接设置游标，不生成新的本地操作；本地逻辑时钟推进到快照中出现过的最大 `counter`。
- 快照损坏（sha256 不符或无法解密）时回退到块路径，并在状态里记录一次 `integrity_failed`，不删除坏快照索引。
- 快照里的 `games`/`sessions` 字段与 `sync.schema.json` 的 wire 形态一致（camelCase），数值型 `rating`/`durationSeconds` 允许整数或浮点，读取方按数值处理。

## 7. 拉取算法

```text
1. 读 manifest（带 ETag）
2. 若本地无数据且存在快照：下载快照 → 校验 sha256 → 解密 → 导入 → cursor = snapshot.cursor
3. 对每个设备：找出 end > cursor[deviceId] 的块，按 start 升序
4. 逐块下载 → 校验 sha256 → 解密 → 合并 → 推进游标（每块提交一次）
5. 若 manifest.revision 在拉取期间变化，回到步骤 1（不覆盖本地）
```

## 8. 上传算法

```text
1. 读 manifest（记录 ETag 与 revision）
2. 取本地 sequence > 最大已上传 sequence 的操作，按块大小切分
3. 每块：加密 → 上传 → HEAD 校验 → 记录到内存索引
4. 重读 manifest；若 revision 变化，把新块合并进最新索引后重试
5. 写 manifest（If-Match 旧 ETag）→ 失败则回到步骤 4
6. 成功后推进 lastUploadedSequence（本地持久化）
```

## 9. 版本化与迁移

- 所有路径带版本（`manifest.v1.enc`、`format: "sync-v1"`、封装头版本字节、`schemaVersion`）。读取方遇到更高版本必须拒绝并给出可读错误，不得猜测。
- 迁移只能是**读取旧格式 → 写新格式 → 保留旧对象**；不得就地改写旧对象。
- 切换后端必须显式确认：先读取/导出当前后端数据，再初始化目标后端，禁止静默合并或覆盖。

## 10. 错误与恢复

| 情况 | 行为 |
| --- | --- |
| 解密失败 / 认证标签错误 | `decryption_failed`，提示口令错误或对象被篡改；本地数据不动 |
| sha256 不匹配 | `integrity_failed`，重试下载一次，仍失败则停止并报告路径 |
| 412 Precondition Failed | 重新读取 manifest 并重试，最多 5 次 |
| 网络中断 | 保留已提交块与游标，下次从游标继续 |
| 快照损坏 | 回退到"manifest + 块"路径，记录 `integrity_failed`，不删除索引 |
| 服务器不支持条件写入 | manifest 走“读取 → 抖动 → 复查 revision”的降级路径；仍冲突则 `precondition_failed` |
| 401 / 403（S3 签名或 WebDAV 凭据错误） | `unauthorized`；不修改本地数据，不删凭据 |
| 远端不存在 manifest | 视为全新远端：创建 manifest（`If-None-Match: *`），不视为错误 |

## 11. 后端切换与迁移

文件后端与 Go 服务之间切换必须是显式操作，任何一个方向都不得静默合并或覆盖：

```text
1. 用户选择目标后端并填写配置（S3/WebDAV 还需设置同步口令）
2. 客户端展示切换确认：当前待上传操作数、已应用操作数、上次同步时间、
   目标后端已有数据会被拉取并合并的说明
3. 确认后：保留本地业务表与操作日志，清空游标、resume 与“设备已注册”标记
4. 连接目标后端 → 注册设备 → 正常 push/pull
5. 记录 sync.backendSwitchedAt 与 sync.backend，旧后端配置与凭据只在用户明确保留时留在设置里
```

- 切换前有未上传操作时，确认页必须明确提示“这些操作将上传到新的后端”。
- 从 Go 服务切换到文件后端时，目标后端若已有数据，客户端按普通合并规则处理，不做删除或重置。
- 口令错误、目标不可达或权限不足都必须停在“尚未切换”的状态，本地数据不受影响。
- 同一台设备不要同时向两个后端上传：切换完成后只保留一个活动后端。

## 12. 客户端错误码映射

`SyncTransport` 的错误码在三端保持一致，UI 只按 `code` 分支：

| code | 触发条件 | 可重试 |
| --- | --- | --- |
| `unauthorized` | 401/403、S3 签名被拒、WebDAV 凭据被拒 | 否 |
| `decryption_failed` | 口令错误、AAD 不符、认证标签校验失败 | 否 |
| `integrity_failed` | 解密成功但 `sha256` 不符或 JSON 截断 | 是（重新下载一次） |
| `schema_unsupported` | 封装头或 manifest 版本高于本端支持 | 否 |
| `precondition_failed` | 条件写入连续冲突 | 是（用户重试） |
| `offline` | 连接失败、超时、DNS 失败 | 是 |
| `unavailable` | 5xx、限流重试耗尽 | 是 |
| `invalid_configuration` | endpoint/bucket/URL 缺失或格式错误 | 否 |
