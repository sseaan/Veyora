# 备份与恢复

备份分三部分，缺一不可：

1. **本地数据库**（游戏、会话、操作日志）。
2. **同步后端**（Go 服务的 SQLite、S3 桶、WebDAV 目录）。
3. **凭据与同步口令**（不随数据库备份，需要单独保存）。

> 同步口令遗失后远端密文无法恢复；本地数据不受影响，但不要把它当成备份。

## 1. macOS

### 位置

```text
~/Library/Application Support/Veyora/veyora.db
~/Library/Application Support/Veyora/veyora.db-wal
~/Library/Application Support/Veyora/veyora.db-shm
```

### 备份（推荐退出应用）

```bash
# 退出 Veyora 后：
cp -R "$HOME/Library/Application Support/Veyora" \
      "$HOME/Documents/Veyora-backup-$(date +%F)"
```

或在线备份（应用运行时，WAL 安全）：

```bash
sqlite3 "$HOME/Library/Application Support/Veyora/veyora.db" \
  ".backup '$HOME/Documents/Veyora-$(date +%F).db'"
```

### 恢复

1. 退出 Veyora。
2. 用备份替换 `veyora.db`，**删除同目录的 `-wal` 与 `-shm`**。
3. 启动应用，确认游戏/会话数量与备份时一致。

Keychain 中的凭据不随数据库备份：新机器需要重新输入同步令牌、Steam Key、S3/WebDAV 凭据与同步口令。

## 2. HarmonyOS

应用数据位于系统沙箱，无法像 macOS 那样直接拷贝文件。

- 使用系统"备份与恢复"、手机克隆或云备份功能备份整个应用；
- 或确保数据已同步到 Go/S3/WebDAV，再在新设备上重新连接；
- **卸载应用会删除本地数据库**；卸载前请确认已同步完成（设置页显示"正常/待上传 0"）。

新设备首次同步：

1. 安装应用，选择同一个同步后端；
2. S3/WebDAV 需要再次输入**同一个同步口令**（不存在自动继承）；
3. 空库会自动使用最新快照引导，随后拉取增量块；
4. 若本地已有数据（例如先离线录入），则走块合并，不会覆盖本地记录。

## 3. 同步后端

### Go 自部署服务

```bash
# 在线备份（推荐）
sqlite3 /var/lib/veyora/veyora.db ".backup '/backup/veyora-$(date +%F).db'"

# 或停机复制整个数据目录
systemctl stop veyora
tar czf veyora-data-$(date +%F).tar.gz -C /var/lib veyora
systemctl start veyora
```

恢复：停服务 → 用备份替换 `veyora.db`（同时删除 `-wal`/`-shm`）→ 启动。
令牌哈希保存在数据库中，恢复后原令牌继续有效；服务端不保存明文令牌。

### S3 兼容存储

- 开启桶版本控制，或定期复制整个 `<prefix>/` 到另一个前缀/桶；
- 备份是密文，仍然需要同步口令；
- 客户端从不删除旧块与旧快照，复制前缀即可得到完整历史。

### WebDAV

- 直接备份整个 `<prefix>/` 目录；
- 备份是密文，仍然需要同步口令；
- 恢复时复制回同一路径；manifest 指向的块必须一起恢复。

## 4. 同步口令与凭据

| 情况 | 结果 | 处理 |
| --- | --- | --- |
| 忘记同步口令 | 远端密文不可解密，本地数据完好 | 重新设置同步目标（新前缀/bucket）或删除远端旧数据 |
| 丢失 Go 令牌 | 无法连接该实例 | `veyora-server token create` 生成新令牌；旧令牌不影响数据 |
| 丢失 S3 Secret / WebDAV 密码 | 无法连接存储 | 在云厂商/服务器重新生成，客户端重新填写 |
| 丢失 Steam API Key | 无法导入/刷新元数据 | 在 Steam 重新生成；不影响已导入数据 |
| 丢失 SteamGridDB Key | 无法更换艺术图 | 重新生成；已选艺术图 URL 仍然有效 |

口令与密钥**不要**和数据库备份放在同一份压缩包里。

## 5. 恢复演练清单

- [ ] 备份文件可以打开，游戏数与会话数符合预期。
- [ ] 在临时目录恢复到新数据库，应用能启动并显示统计。
- [ ] S3/WebDAV 恢复后用正确口令能拉取；错误口令被拒绝且本地数据不变。
- [ ] Go 服务恢复后，已有设备无需重新配对即可同步。
- [ ] 记录"备份日期、应用版本、schema 版本、同步后端类型"，与口令分开保存。
