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
bytes 4..7     : uint32 big-endian salt length
bytes 8..11    : uint32 big-endian nonce length (always 12)
bytes 12..15   : uint32 big-endian tag length (always 16)
bytes 16..     : salt || nonce || ciphertext || tag
```

- 每个对象独立随机 salt（16 字节）与 nonce（12 字节），**绝不重复使用 nonce**。
- 密钥 = `PBKDF2-HMAC-SHA256(passphrase, salt, 600000 iterations, 32 bytes)`。迭代次数随对象保存，未来可提升而不破坏旧数据。
- 附加认证数据（AAD）= 对象的远端路径（含 prefix），例如 `veyora-sync/changes/<device>/0000000001-0000000500.json.enc`。这样重命名或移动对象会导致解密失败，防止块被张冠李戴。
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
  "checksum": "sha256 of canonical JSON of the object with checksum removed"
}
```

- `sha256` 是**解密后明文**的 SHA-256（十六进制小写），用于检测截断和错块。
- `checksum` 让读取方在解密后自检 manifest 完整性；写入时最后计算。
- `revision` 每次 manifest 成功写入后 +1，用于条件写入的乐观并发控制。

## 4. 条件写入与并发

### S3

- `PUT manifest.v1.enc` 使用 `If-Match: "<etag>"`（或 `If-None-Match: *` 首次创建）。收到 `412 Precondition Failed` 表示其他设备已更新：重新读取 → 合并索引 → 重试。
- 块与快照文件写入前先 `HEAD` 确认不存在；存在且路径相同即视为已写成功（内容由 `sha256` 校验），不覆盖。
- 分片上传仅在对象超过 8 MB 时使用；失败后重试整块，不做部分续传。

### WebDAV

- 使用 `GET` 拿到 manifest 与其 `ETag`/`Last-Modified`；写入时带 `If-Match`（存在旧 ETag）或 `If-None-Match: *`。
- 块与快照：先写 `path.tmp-<uuid>` → `MOVE` 到最终路径（或 `PUT` + 后续 `HEAD` 校验长度与 sha256）。目标已存在且校验通过则跳过。
- 服务器不支持条件写入时（无 ETag），退化为：读 manifest → 等待随机 0–500 ms → 再读一次，若 `revision` 变化则重试；连续 3 次冲突则向用户报 `precondition_failed`，不覆盖。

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
- 新设备首次同步：manifest → 最新快照 → 拉取 `cursor` 之后的所有块。
- 快照只读；新快照写入新文件，manifest 指向最新若干份（默认保留 3 份）。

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
| 快照损坏 | 回退到"manifest + 块"路径，删除坏快照索引并记录 |
