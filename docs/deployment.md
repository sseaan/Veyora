# 自部署同步服务

`veyora-server` 是一个单二进制、单用户的同步服务：SQLite 数据文件 + 个人实例令牌。它保存**操作日志**而不是游戏数据，因此不需要按客户端模型建表，也不会因为客户端升级而需要迁移业务表。

## 1. 要求

- macOS / Linux（amd64、arm64）
- 一个可写的持久目录（默认 `./data`）
- 建议：反向代理或内置 TLS

## 2. 安装

### 从源码

```bash
go build -trimpath -o veyora-server ./services/sync-server
sudo install -m 0755 veyora-server /usr/local/bin/veyora-server
```

### Docker

```bash
docker build -t veyora-server:0.1.0 .

docker run -d --name veyora \
  -p 127.0.0.1:8787:8787 \
  -v veyora-data:/data \
  -e VEYORA_LISTEN=0.0.0.0:8787 \
  veyora-server:0.1.0
```

容器内以 `nonroot` 运行，数据卷必须可写。`VEYORA_LISTEN=0.0.0.0:8787` 只应配合 Docker 的端口绑定 `127.0.0.1` 或前置反向代理使用；直接暴露到公网时必须配置 TLS。

## 3. 初始化

```bash
veyora-server -data-dir /var/lib/veyora init
```

输出：

```text
data directory: /var/lib/veyora
database:       /var/lib/veyora/veyora.db
schema version: 1

Created the first personal instance token. It is shown ONCE:

  vey_XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX

Store it in the client's Keychain / secure storage. Server-side hash:
  <sha256>
```

- 令牌只显示一次，服务端只保存 `SHA-256` 哈希。
- 再次执行 `init` 不会重复创建令牌。
- 客户端在设置页粘贴的就是这一串 `vey_...`。

## 4. 运行

```bash
VEYORA_LISTEN=127.0.0.1:8787 \
VEYORA_DATA_DIR=/var/lib/veyora \
veyora-server serve
```

### 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `VEYORA_LISTEN` | `127.0.0.1:8787` | 监听地址 |
| `VEYORA_DATA_DIR` | `./data` | 数据目录，内含 `veyora.db` |
| `VEYORA_TOKEN_HASH` | 空 | 引导令牌哈希，逗号分隔；用于无 CLI 的纯容器部署 |
| `VEYORA_TLS_CERT` / `VEYORA_TLS_KEY` | 空 | 内置 TLS，必须成对设置 |
| `VEYORA_ALLOW_INSECURE_HTTP` | `0` | 允许在非回环地址上明文 HTTP |
| `VEYORA_MAX_BATCH` | `1000` | 单次 push 最大操作数 |
| `VEYORA_MAX_PULL` | `5000` | 单次 pull 最大操作数 |

**安全默认**：未配置 TLS 且监听非回环地址时，服务拒绝启动，除非显式设置 `VEYORA_ALLOW_INSECURE_HTTP=1`（仅用于受信内网）。

### 生成额外令牌

```bash
veyora-server -data-dir /var/lib/veyora token create -label "Sean 的 MacBook"
veyora-server -data-dir /var/lib/veyora token list
veyora-server -data-dir /var/lib/veyora token revoke -hash <完整 sha256>
```

建议每台设备一个令牌，撤销时不影响其他设备。

### 设备管理

```bash
veyora-server -data-dir /var/lib/veyora device list
veyora-server -data-dir /var/lib/veyora device revoke -id <device-uuid>
```

被撤销的设备 push 返回 `403 forbidden`，pull 仍可读取（便于迁移数据）。

## 5. systemd

```ini
[Unit]
Description=Veyora sync server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=veyora
Group=veyora
StateDirectory=veyora
Environment=VEYORA_LISTEN=127.0.0.1:8787
Environment=VEYORA_DATA_DIR=/var/lib/veyora
ExecStart=/usr/local/bin/veyora-server serve
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ReadWritePaths=/var/lib/veyora

[Install]
WantedBy=multi-user.target
```

```bash
sudo useradd --system --home /var/lib/veyora --shell /usr/sbin/nologin veyora
sudo -u veyora veyora-server -data-dir /var/lib/veyora init
sudo systemctl enable --now veyora
```

## 6. TLS 与反向代理

### 内置 TLS

```bash
VEYORA_TLS_CERT=/etc/ssl/veyora/fullchain.pem \
VEYORA_TLS_KEY=/etc/ssl/veyora/key.pem \
VEYORA_LISTEN=0.0.0.0:8787 \
veyora-server serve
```

### Nginx 反代

```nginx
server {
    listen 443 ssl http2;
    server_name veyora.example.com;

    ssl_certificate     /etc/letsencrypt/live/veyora.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/veyora.example.com/privkey.pem;

    client_max_body_size 10m;

    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 120s;
    }
}
```

客户端填写 `https://veyora.example.com`。服务本身不读取 `X-Forwarded-*`，日志记录直连地址。

## 7. 备份与恢复

只需备份数据目录：

```bash
# 在线备份（推荐，WAL 安全）
sqlite3 /var/lib/veyora/veyora.db ".backup '/backup/veyora-$(date +%F).db'"

# 或停机后复制整个目录
systemctl stop veyora
tar czf veyora-data-$(date +%F).tar.gz -C /var/lib veyora
systemctl start veyora
```

恢复：停服务 → 用备份替换 `veyora.db`（同时删除 `-wal` / `-shm`）→ 启动服务。

配置文件中不含明文令牌；令牌只在初始化时显示一次，丢失后需重新创建。

## 8. 升级

1. 备份数据目录。
2. 替换二进制。
3. 启动时自动执行迁移；若数据库 schema 版本高于二进制支持版本，服务拒绝启动（不会降级破坏数据）。

```bash
veyora-server -data-dir /var/lib/veyora status   # 查看 schema 与统计
```

### 回滚

1. 停止服务。
2. 用升级前备份替换 `veyora.db`（删除 `-wal` / `-shm`）。
3. 换回旧二进制启动。
4. 不要用旧二进制直接打开新 schema 数据库：服务会拒绝启动，这是预期的保护行为。
   客户端操作日志对新版本字段向前兼容，回滚客户端不会删除远端数据，但旧 UI 可能不展示新字段。

## 9. 安全边界

- Go 服务保存**结构化同步数据**，不做端到端加密；安全依赖 HTTPS、令牌和服务器自身。
- 服务端只存令牌哈希；日志不记录令牌、请求体内容或 Steam API Key。
- Steam API Key、S3 Secret、WebDAV 密码只存在于客户端安全存储，永远不会发到本服务。
- 个人实例不提供注册、找回、多用户隔离；请勿公开分享实例 URL 与令牌。

## 10. 快速验证

```bash
TOKEN=vey_...
BASE=http://127.0.0.1:8787

curl -s $BASE/v1/health
# {"status":"ok","schemaVersion":1,"serverTime":"..."}

curl -s -H "Authorization: Bearer $TOKEN" $BASE/v1/sync/status
# {"schemaVersion":1,"cursor":{},"operationCount":0,"tombstoneCount":0,"devices":[],...}

curl -s -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"deviceId":"11111111-1111-4111-8111-111111111111","displayName":"CLI","platform":"macos"}' \
  $BASE/v1/devices/register
```

完整请求/响应结构见 `/contracts/sync/sync-protocol.md`。

## 11. 故障排查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 启动即退出，提示 plain HTTP | 非回环地址未配 TLS | 配证书或加 `VEYORA_ALLOW_INSECURE_HTTP=1`（仅内网） |
| `401 unauthorized` | 令牌错误或已撤销 | `token list` 检查状态，重新创建 |
| `403 device is not registered` | 客户端未先注册设备 | 客户端设置页重新连接，或检查 `deviceId` |
| `409 sequence_conflict` | 两台设备复用了同一个 deviceId | 在客户端重置设备 ID（会导致重复操作，需谨慎） |
| `409 conflict` on push | 同一 `opId` 内容不同 | 客户端 bug：`opId` 必须与内容一一对应 |
| `422 schema_unsupported` | 客户端比服务端新 | 升级服务端，或使用匹配版本的客户端 |
| `database is locked` | 多个进程共用同一文件 | 只运行一个服务实例，或用 WAL + `busy_timeout`（默认已开） |
| schema 版本不匹配 | 用旧二进制打开新数据库 | 升级二进制；不要尝试手动改 `user_version` |

## 12. S3 / WebDAV 同步目标

三种后端**并列可选**，客户端设置页只能同时启用一个：`自部署服务`、`S3 兼容存储`、`WebDAV`。
文件后端不运行 Veyora 服务，数据直接落在用户自己的存储里，靠客户端口令做端到端加密。

### 12.1 远端布局

```text
<prefix>/
  manifest.v1.enc                     索引：设备、变更块、快照、checksum（唯一可变对象）
  changes/<device-id>/<start>-<end>.json.enc   只增不改的变更块
  snapshots/<snapshot-id>.json.enc             物化快照（新设备首同步用）
```

所有对象都是二进制密文；对象路径参与 GCM 的 AAD，搬动或改名会导致解密失败。
格式与规范化规则见 `/contracts/sync/sync-v1-file-format.md`。

### 12.2 S3 配置

| 字段 | 说明 |
| --- | --- |
| Endpoint | `https://s3.us-east-1.amazonaws.com`、`https://<account>.r2.cloudflarestorage.com`、`https://minio.local:9000` |
| Bucket | 已存在的桶；客户端不会创建桶 |
| Region | 参与 SigV4；为空时默认 `us-east-1` |
| Prefix | 桶内前缀，默认 `veyora-sync` |
| Access Key ID / Secret | 只保存在本机安全存储；Secret 不会出现在日志或同步对象里 |
| 路径风格 | AWS 域名默认虚拟主机风格，其它兼容存储默认路径风格；可手动覆盖 |

需要的权限只有 `GetObject` / `PutObject` / `HeadObject`（以及 `ListBucket` 可选）。
客户端使用 `If-Match` / `If-None-Match` 做条件写入；桶若开启了对象锁或版本控制，
旧的 manifest 版本仍然可以读取，但客户端只会写入最新 revision。

### 12.3 WebDAV 配置

| 字段 | 说明 |
| --- | --- |
| 目录地址 | 已存在的集合，例如 `https://dav.example.com/remote.php/dav/files/me/Veyora` |
| 子目录 | 在集合内创建的前缀，默认 `veyora-sync` |
| 用户名 / 密码 | HTTP Basic；建议使用应用专用密码 |

服务器需要支持 `PUT`、`GET`、`HEAD` 和 `ETag`。不支持 `HEAD` 的服务器会自动回退到 `GET`；
忽略条件头的服务器由“写入后回读 revision”兜底，冲突会重试而不是覆盖。

### 12.4 同步口令

- 仅 S3 / WebDAV 需要；至少 8 个字符。
- 口令只保存在本机安全存储（macOS Keychain / HarmonyOS Asset Store），**不上传、不写入同步对象、不随数据同步**。
- 新设备必须重新输入同一个口令才能读取已有数据。
- **忘记口令无法恢复远端数据**：客户端不会上传任何可用于找回的校验值；本地数据不受影响，
  可以重新导出一个新的加密目标。
- 口令错误时远端对象解密失败（`decryption_failed`），本地数据、游标和操作日志保持不变。

### 12.5 切换后端

切换是显式操作，界面必须先用确认页列出：

- 当前待上传操作数（会推送到新后端）；
- 本地游戏数量（不会被删除）；
- 新后端已有数据会被拉取并与本地库合并。

确认后客户端清空游标与“设备已注册”标记、保留本地库与操作日志，然后连接新后端。
取消、口令错误、目标不可达都不会改变当前配置。切换规则见
`contracts/sync/sync-v1-file-format.md` §11。

### 12.6 故障排查（文件后端）

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `decryption_failed` | 口令错误、对象被篡改或 AAD 不匹配 | 重新输入口令；确认对象没有被改名/移动 |
| `integrity_failed` | 下载内容与 manifest 的 sha256 不符 | 重试一次；仍失败检查存储是否截断上传 |
| `precondition_failed` | 多设备同时写 manifest，重试耗尽 | 稍后手动同步；确认没有两个客户端共用同一设备 ID |
| `schema_unsupported` | 远端格式版本高于客户端 | 升级客户端；不要手动改 `manifest.v1.enc` |
| `unauthorized` | S3 签名错误或 WebDAV 凭据被拒 | 检查 Access Key / 应用密码与系统时间 |
| `offline` | DNS、TLS、超时 | 网络恢复后自动重试，本地编辑不受影响 |
| 首同步很慢 | 每个对象独立 PBKDF2（600k 次） | 正常现象；快照会随块增长生成，之后首同步显著变快 |

### 12.7 备份

- S3：开启桶版本控制即可保留历史对象；恢复时复制回同一前缀。
- WebDAV：直接备份整个前缀目录。
- 备份是密文，仍然需要同步口令才能读取；请把口令与备份分开保存。
