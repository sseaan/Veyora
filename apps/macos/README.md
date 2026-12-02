# Veyora for macOS

SwiftUI 客户端，最低 macOS 26。使用 SwiftPM 构建，不依赖 `.xcodeproj`。

## 构建与测试

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

swift build           # 编译
swift test            # 核心层测试（读取 /tests/fixtures）
./Scripts/build-app.sh # 生成 build/Veyora.app（含 Resources/AppIcon.icns）
open build/Veyora.app

# 只在 docs/images/icon.png 变更后需要：重新生成应用图标
./Scripts/make-icon.sh
```

## 结构

```text
Sources/
  VeyoraCore/         平台无关核心（可被测试直接引用）
    Domain/           模型、校验、字段级合并（与 Go 参考实现对齐）
    Store/            SQLite、迁移、操作日志、冲突
    Sync/             SyncTransport、HTTP 传输、同步引擎、后端配置
    Sync/File/        sync-v1 加密封装、manifest、S3 与 WebDAV 适配器
    Steam/            Steam 客户端、导入预览/报告、元数据、SteamGridDB 艺术图
    Security/         Keychain 封装
    Stats/            统计（与 internal/stats 对齐）
  VeyoraApp/          SwiftUI 界面
    Library/          游戏库、编辑器
    Detail/           游戏详情与会话列表
    Sessions/         会话录入
    Timeline/         时间线
    Stats/            基础统计面板
    Settings/         同步、设备、冲突、数据
    Onboarding/       首次启动
Tests/VeyoraCoreTests/
Scripts/
  build-app.sh        组装 .app（Info.plist、图标、ad-hoc 签名）
  make-icon.sh        由共享 PNG 生成 Resources/AppIcon.icns
Resources/
  AppIcon.icns        Dock/Finder 图标
```

## 设计要点

- **本地优先**：每次编辑在一个 SQLite 事务里同时写业务行和 `change_operations` 行；UI 不等待网络。
- **字段级合并**：与 `internal/domain` 相同的版本比较规则；未知字段保存在 `extra_fields` 并在下次 push 原样带回。
- **离线队列**：`change_operations.uploaded_at IS NULL` 即待上传；同步失败只记录错误，不阻塞编辑。
- **凭据**：同步令牌、S3 Secret、WebDAV 密码与同步口令只存 Keychain（service `dev.veyora.app`），
  不进数据库、日志或同步数据。
- **文件后端**：S3/WebDAV 把变更块与 manifest 加密后写入用户存储；manifest 用条件写入 + 回读
  revision 验证，块只增不改；新设备空库时优先用快照引导，否则按块合并。
- **统计口径**：导入时长永远不参与日期维度；空数据时显示引导而不是零值图表。
- **视图**：游戏库支持列表（模糊 Hero 背景）与卡片（封面铺满，2/3 列）；详情页为
  刮削墙布局（模糊背景 + 海报 + 图标统计条 + 概览/记录标签页）。

## Steam 导入

- 设置页填写 SteamID64 与 Web API Key（Key 只进 Keychain），先**验证并预览**再确认导入。
- 去重键 `steam:<appid>`；已删除的本地游戏不复活；用户改过的标题不会被覆盖（`steam_title_at_import` 标记）。
- 导入只写来源字段与累计时长，新建游戏固定为"待玩"；Steam 不提供历史逐次会话。
- 详情页按需拉取 `appdetails`（7 天缓存），只更新类型/发行年份/封面；提供 SteamDB 外链。
- 可选 SteamGridDB：详情页更换封面/横幅，选择写入 `coverArtURL` / `heroArtURL` 并随同步数据同步；
  无 Key 时使用 Steam 官方图。

## 统计仪表盘

- 区间预设（近 7/30/90 天、本月、今年、全部）与趋势粒度（日/周/月）。
- 汇总、区间对比、趋势、日历热力图、连续天数、排行、平台、状态分布、标签/类型/年份分组、
  待玩 backlog 曲线；空状态与"只有导入时长"提示按契约区分。
- 统计在区间/数据变化时计算一次并缓存；排行与分组分页展开；超大数据范围会截断并提示。
- 热力图按可用宽度缩放格子，窄窗口下不会撑宽侧边栏或裁切卡片。

## 版本 1.0.0

已完成：本地游戏库、详情、手动会话、时间线、完整统计仪表盘、设置、引导；Go 服务、S3 与 WebDAV
三种后端及客户端加密、快照引导、后端切换与冲突处理；Steam 导入（预览/报告/按需元数据）与可选的
SteamGridDB 艺术图。

测试：`swift test` 覆盖领域逻辑、合并、统计、v1→v2 数据库迁移、加密向量（与 Go/ArkTS 共享）、
manifest checksum、SigV4 已知向量、S3/WebDAV 条件写入、文件同步的双设备/离线重试/冲突场景、
Steam 失败不修改本地库等。

发布相关：`docs/privacy.md`、`docs/backup.md`、`docs/release.md`。

## 已知限制

完整列表见 `docs/release.md` §7。常见项：

- 同步冲突处理提供"保留本地/保留远端/已手动合并"，尚无逐字段合并编辑器。
- 每个加密对象独立使用 PBKDF2（600k 次），库很大时首同步按对象数变慢；快照会随块生成。
- 远端快照只保留最新 3 份索引，旧密文对象不自动删除。
- Steam 不下发历史逐次会话；SteamGridDB 为可选第三方服务，失败时回退 Steam 官方图。
- 统计区间为固定预设，热力图固定 53 周；自定义起止日期后续提供。
- 应用构建产物未签名/未公证，对外分发需自行配置证书。
