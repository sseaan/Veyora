<div align="center">

<img alt="Veyora" src="./docs/images/icon.png" width="128">

# Veyora

**本地优先的个人游戏记录工具 —— macOS + HarmonyOS，原生两端，三种自选同步后端。**

[![Release](https://img.shields.io/github/v/release/sseaan/Veyora?logo=github&logoColor=white&labelColor=24292f&color=155eef)](https://github.com/sseaan/Veyora/releases)
[![CI](https://img.shields.io/github/actions/workflow/status/sseaan/Veyora/ci.yml?logo=github&logoColor=white&label=CI&labelColor=32b583&color=12b76a)](https://github.com/sseaan/Veyora/actions/workflows/ci.yml)
[![Release build](https://img.shields.io/github/actions/workflow/status/sseaan/Veyora/release.yml?logo=github&logoColor=white&label=release&labelColor=7a5af8&color=9b8afb)](https://github.com/sseaan/Veyora/actions/workflows/release.yml)
![macOS](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white&labelColor=545759&color=1d1d1f)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-API%2023%2B-0a59f7?labelColor=1d1d1f&color=0a59f7)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-f05138?logo=swift&logoColor=white&labelColor=1d1d1f&color=f05138)
![ArkTS](https://img.shields.io/badge/ArkTS-ArkUI-0a59f7?labelColor=1d1d1f&color=0a59f7)
![Go](https://img.shields.io/badge/Go-sync%20server-00add8?logo=go&logoColor=white&labelColor=1d1d1f&color=00add8)
[![License](https://img.shields.io/github/license/sseaan/Veyora?labelColor=7d89b0&color=5d6b98)](./LICENSE)

</div>

> 游戏库、逐次游玩记录、完整统计都在本机数据库里。没有账号、没有遥测、没有后台自动采集；同步只走你自己选择的后端 —— 自部署 Go 服务、S3 兼容存储或 WebDAV，后两者使用客户端加密。

**适合你，如果：**
- 想认真记录每次玩了什么、玩了多久，而不是只依赖平台累计时长
- 希望 macOS 和 HarmonyOS 共用一套记录、统计与冲突规则
- 想用自己的服务器或对象存储同步，数据不经过第三方托管
- 在意凭据安全：Steam Key、S3 Secret、WebDAV 密码和同步口令只留在系统安全存储

**不适合你，如果：**
- 需要社交、好友、公共主页或排行榜
- 想要后台自动识别游戏进程、自动生成会话
- 需要 Steam 以外的平台导入或成就系统

<div align="center">

### 截图

<table>
  <tr>
    <td align="center" width="25%"><img src="./docs/images/harmonyos-library.jpeg" alt="游戏库" width="240"><br><sub>游戏库 · 卡片视图</sub></td>
    <td align="center" width="25%"><img src="./docs/images/harmonyos-detail.jpeg" alt="游戏详情" width="240"><br><sub>游戏详情 · 概览</sub></td>
    <td align="center" width="25%"><img src="./docs/images/harmonyos-record.jpeg" alt="记录游玩" width="240"><br><sub>记录游玩 · 底部卡片</sub></td>
    <td align="center" width="25%"><img src="./docs/images/harmonyos-stats.jpeg" alt="统计" width="240"><br><sub>统计 · 趋势与热力图</sub></td>
  </tr>
</table>

<sub>截图来自 HarmonyOS 模拟器；macOS 使用相同的信息架构与统计口径。</sub>

</div>

---

<details>
<summary><strong>目录</strong></summary>

- [功能](#功能)
- [安装](#安装)
- [快速开始](#快速开始)
- [从源码构建](#从源码构建)
- [架构](#架构)
- [数据与隐私](#数据与隐私)
- [文档](#文档)
- [维护与贡献](#维护与贡献)
- [版本与许可证](#版本与许可证)

</details>

---

## 功能

<details open>
<summary><strong>游戏库与记录</strong></summary>

- **游戏库**：列表 / 卡片两种视图，搜索名称、别名、标签和平台；按状态、平台、标签、评分筛选；最近游玩、累计时长、评分、添加时间、名称排序。
- **游戏详情**：封面 / 横幅、状态、0–10 半分评分、标签、类型、发行年份、开始/完成日期、游戏级备注；Steam 官方图与自定义艺术图自动回退。
- **逐次记录**：日期、时长（正数）、可选精确开始/结束时间、平台、备注。新增使用底部半模态卡片，编辑保留完整页面；删除是可恢复墓碑。
- **本地优先**：每次编辑在一个本地事务里同时写业务行和操作日志，UI 不等待网络；离线可完整读写。
</details>

<details>
<summary><strong>统计仪表盘</strong></summary>

- **区间**：近 7 / 30 / 90 天、本月、今年、全部；趋势粒度 日 / 周 / 月。
- **总览**：总时长（本地 + 导入分开）、区间时长、会话与活跃天数、完成率、待玩 backlog、连续游玩。
- **深度**：阶段对比、时长趋势、53 周日历热力图、最长连续、时长排行、平台分布、状态分布、标签/类型/年份分组、待玩 backlog 曲线。
- **口径**：导入时长永远不伪造日期；空数据、只有导入时长、区间无会话都有独立空状态；排行与分组分页展开，大范围自动按周/月并提示。
</details>

<details>
<summary><strong>Steam 导入与艺术图</strong></summary>

- **Steam 导入**：SteamID64 + Web API Key（Key 只进系统安全存储）；验证凭据 → 预览新增/更新/跳过 → 确认导入 → 本地报告。
- **去重与保护**：`steam:<appid>` 稳定去重；已删除游戏不复活；用户改过的标题不会被覆盖；状态、评分、标签、备注、日期、艺术图不被导入修改。
- **按需元数据**：打开详情或手动刷新时请求 Steam Store API，7 天缓存；只更新类型、发行年份和封面。提供 SteamDB 外链。
- **SteamGridDB（可选）**：详情页更换封面/横幅，选择写入同步字段并标注作者；无 Key 时完全使用 Steam 官方图。
</details>

<details>
<summary><strong>同步</strong></summary>

- **统一 `SyncTransport`**：Go 服务、S3、WebDAV 三种后端共享操作日志、向量游标、字段级合并与冲突恢复。
- **本地优先**：操作先落本地；启动、回前台、网络恢复或编辑防抖后增量同步；失败只记录状态，不阻塞记录。
- **S3 / WebDAV**：`sync-v1` 加密对象（PBKDF2 + AES-256-GCM）、不可变变更块、条件写入 manifest、快照引导、断点续传。口令不上传。
- **显式切换**：切换后端需要确认，清空游标但保留本地库与待上传操作；不会静默合并或覆盖。
- **冲突**：字段级版本比较；并发编辑保留确定胜出值，另一份值进入冲突记录，可在设置中保留本地/远端或标记已合并。
</details>

---

## 安装

从 [GitHub Releases](https://github.com/sseaan/Veyora/releases) 下载。

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| macOS | `Veyora-<version>-macos.zip` / `.dmg` | macOS 26+；ad-hoc 签名、未公证，首次启动请右键 → 打开 |
| HarmonyOS | `Veyora-<version>-harmonyos-unsigned.hap` | API 23+；**未签名**，需在 DevEco Studio 配置自动签名或使用自己的调试证书后安装 |
| 同步服务 | `veyora-server-<version>-<os>-<arch>.tar.gz` | Linux / macOS，amd64 / arm64；部署见 `docs/deployment.md` |

macOS 如果提示“已损坏”，在确认 SHA-256 后仅对该应用移除隔离标记：

```bash
xattr -dr com.apple.quarantine /Applications/Veyora.app
```

不要关闭整机 Gatekeeper。发布页的 `SHA256SUMS.txt` 提供所有制品的校验和。

---

## 快速开始

1. 首次启动可直接跳过同步，先在游戏库新建游戏，或到设置中用 SteamID + API Key 导入 Steam 库。
2. 在游戏详情点“记录游玩”，填写日期与时长；时间线会按日期汇总会话。
3. 统计页选择区间查看趋势、热力图、排行与分组；导入时长单独计入总览，不参与日期维度。
4. 需要多设备时，在设置中选择同步方式：
   - **Go 自部署服务**：填写服务 URL 与个人实例令牌；
   - **S3 兼容存储**：endpoint、bucket、region、prefix、Access Key 与 Secret；
   - **WebDAV**：目录 URL、子目录、用户名与密码/应用密码。
5. S3 / WebDAV 需要设置**同步口令**（至少 8 位）。口令不上传、不进入同步数据，**遗失后远端数据无法恢复**，请与备份分开保存。

---

## 从源码构建

### 依赖

| 组件 | 要求 |
| --- | --- |
| Go | 1.27+（`go.mod`） |
| macOS | macOS 26 + Xcode（Swift 6.2 / SwiftPM，无 `.xcodeproj`） |
| HarmonyOS | DevEco Studio（API 23+ SDK，hvigor） |
| 可选 | Docker（Go 服务镜像） |

```bash
git clone https://github.com/sseaan/Veyora.git
cd Veyora

# 同步服务
make server-build && ./bin/veyora-server serve
# 或：make server-run / docker build -t veyora-server:1.0.0 .

# Go 测试（领域、统计、同步、服务端）
make test

# macOS
cd apps/macos
swift test
./Scripts/build-app.sh      # build/Veyora.app
open build/Veyora.app

# HarmonyOS
cd apps/harmonyos
./Scripts/build.sh          # entry-default-unsigned.hap
./Scripts/test.sh           # 构建 + 安装 + 在模拟器/设备跑夹具测试
```

签名策略：

- 仓库不包含 macOS 证书或 HarmonyOS 签名材料；macOS 构建使用 ad-hoc 签名，HarmonyOS HAP 为 unsigned。
- HarmonyOS 侧载前在 DevEco Studio 中配置自动签名，或使用自己的调试证书。
- 发布工作流使用 unsigned HAP 与 ad-hoc macOS 包；需要正式分发的签名/公证请自行补在构建步骤里。

---

## 架构

```text
apps/macos (SwiftUI)                    apps/harmonyos (ArkUI)
      │                                        │
      │  SQLite + change_operations            │  RDB + change_operations
      └────────────────┬───────────────────────┘
                       │  SyncTransport
        ┌──────────────┼────────────────────┐
        │              │                    │
  Go 服务         S3（客户端加密）      WebDAV（客户端加密）
        │              │                    │
 services/sync-server └──── /contracts ─────┘
   (Go + SQLite)          schema、合并规则、文件格式、共享夹具
```

- `contracts/` 是唯一契约：字段、枚举、版本比较、错误码、`sync-v1` 文件格式。
- `internal/domain`、`internal/stats`、`internal/syncfile`、`internal/steam` 是 Go 参考实现；三端读取同一批 `tests/fixtures`。
- 客户端只依赖本地数据库；同步是操作日志的增量交换，不是整行覆盖。
- 文件后端：加密不可变块 + 条件写入 manifest + 快照引导；manifest 写完回读 revision 防静默覆盖。

完整分层与数据流见 [`docs/architecture.md`](./docs/architecture.md)。

---

## 数据与隐私

- 没有账号体系、遥测、广告或崩溃上报；核心功能完全离线可用。
- Steam Key、S3 Secret、WebDAV 密码、同步令牌只存 Keychain / Asset Store；不进入数据库、日志或同步对象。
- Go 服务保存结构化操作日志，依赖 HTTPS + 令牌；S3 / WebDAV 保存客户端加密对象，依赖同步口令。
- 删除是墓碑并会同步；卸载客户端会删除本地数据库，请先同步或备份。
- 详细的数据去向、删除与第三方声明见 [`docs/privacy.md`](./docs/privacy.md)。

备份、恢复与口令遗失处理见 [`docs/backup.md`](./docs/backup.md)。

---

## 文档

| 文档 | 内容 |
| --- | --- |
| [`docs/architecture.md`](./docs/architecture.md) | 分层、数据流、文件后端、Steam、统计 |
| [`docs/deployment.md`](./docs/deployment.md) | Go 服务、TLS、令牌、升级/回滚、故障排查 |
| [`docs/privacy.md`](./docs/privacy.md) | 数据去向、凭据、日志、删除 |
| [`docs/backup.md`](./docs/backup.md) | 本地/远端备份、恢复、口令遗失 |
| [`docs/release.md`](./docs/release.md) | 版本兼容、升级/回滚、验证矩阵、已知限制 |
| [`contracts/README.md`](./contracts/README.md) | 数据模型、同步协议、文件格式、Steam/艺术图契约 |
| [`AGENT.md`](./AGENT.md) | 维护标准：修改契约、迁移、测试与发布的固定流程 |
| [`CHANGELOG.md`](./CHANGELOG.md) | 版本记录 |

---

## 维护与贡献

- 修改协议、字段或合并规则时，先改 `contracts/`，再同步 Go 参考实现与两端客户端，最后重新生成夹具并跑三端测试。
- 数据库 schema 变更必须新增迁移，不修改历史迁移；旧客户端拒绝打开新库。
- 提交前至少运行：`make test`、`cd apps/macos && swift test`、`cd apps/harmonyos && ./Scripts/test.sh`。
- 提交信息沿用现有前缀：`feat(scope):`、`fix(scope):`、`test:`、`docs:`、`ci:`、`chore:`。
- 详细规则见 [`AGENT.md`](./AGENT.md)。

---

## 版本与许可证

当前版本 **1.0.0**，变更见 [`CHANGELOG.md`](./CHANGELOG.md)。

本项目使用仓库根目录的 [`LICENSE`](./LICENSE)。
