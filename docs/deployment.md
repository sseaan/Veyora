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
