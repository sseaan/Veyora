# Veyora

一个跨平台的个人游戏记录工具：本地优先、手动逐次记录、完整统计，支持三种自选同步后端。

- macOS：Swift / SwiftUI（macOS 26+）
- HarmonyOS：ArkTS / ArkUI（API 23+）
- 同步：Go 自部署服务、S3 兼容存储、WebDAV（S3/WebDAV 使用客户端加密）

## 功能

- 游戏库：列表/卡片、搜索、状态/平台/标签/评分筛选、排序、编辑与归档。
- 游玩记录：逐次手动录入（日期、时长、可选精确时间、平台、备注），编辑与墓碑删除。
- 统计仪表盘：区间预设、趋势、日历热力图、连续游玩、阶段对比、排行、平台/状态/标签/类型/年份分组、待玩 backlog 曲线。
- Steam 导入：SteamID + API Key，预览/去重/报告；按需拉取商店元数据；不伪造历史会话。
- 艺术图（可选）：SteamGridDB 封面/横幅选择，随同步数据同步。
- 同步：统一 `SyncTransport`；操作日志 + 字段级合并 + 冲突记录；离线可读写，恢复后增量同步。

## 快速开始

```bash
# 同步服务
make server-run

# 测试
make test                     # Go：领域/统计/同步/服务端

# macOS（需要 Xcode）
cd apps/macos && swift test && ./Scripts/build-app.sh

# HarmonyOS（需要 DevEco Studio）
cd apps/harmonyos && ./Scripts/build.sh   # 未签名 HAP，签名在 DevEco 中配置
```

首次启动只需本地即可使用；在设置中配置 Steam 导入或同步后端。

## 文档

| 文档 | 内容 |
| --- | --- |
| `PLAN.md` | 产品决策、范围与阶段 |
| `contracts/` | 数据模型、同步协议、合并规则、文件格式、Steam/艺术图契约 |
| `docs/architecture.md` | 分层、数据流、文件后端、Steam、统计 |
| `docs/deployment.md` | Go 服务部署、TLS、令牌、备份 |
| `docs/privacy.md` | 数据去向、凭据、日志、删除 |
| `docs/backup.md` | 本地/远端备份与恢复、口令丢失处理 |
| `docs/release.md` | 升级/回滚、验证矩阵、已知限制、分发 |
| `CHANGELOG.md` | 版本记录 |

## 测试夹具

`tests/fixtures/` 是 Go、Swift、ArkTS 共用的验收数据（合并、统计、加密对象、Steam 决策）。
修改夹具后运行 `make fixtures` 并确保三端测试通过。

## 许可

见 `LICENSE`。
