# Veyora for HarmonyOS

ArkTS / ArkUI 客户端，基于 Stage 模型，最低 HarmonyOS 6.1.0（API 23）。

## 构建与测试

需要本机安装 DevEco Studio（默认 `/Applications/DevEco-Studio.app`，可用 `DEVECO_HOME` 覆盖）。

首次 clone 后先安装测试依赖（ohpm 在 DevEco 的 `Contents/tools/ohpm/bin`）：

```bash
ohpm install --all            # 安装 @ohos/hypium
```

```bash
./Scripts/setup-signing.sh    # 生成本地调试签名材料（.sign/，已 gitignore）
./Scripts/build.sh            # debug HAP（自动补签名）
./Scripts/build.sh release    # release HAP
./Scripts/test.sh             # 构建 + 安装 + 在设备/模拟器上跑夹具测试
./Scripts/sync-fixtures.sh    # 从 /tests/fixtures 同步共享夹具
```

产物：`entry/build/default/outputs/default/entry-default-signed.hap`。

签名使用 HarmonyOS SDK 随附的 OpenHarmony 调试证书与 profile 模板，由
`Scripts/setup-signing.sh` 按当前 bundleName 重新签发，无需华为开发者账号；
`build.sh` / `test.sh` 会自动执行该脚本。材料位于 `.sign/`（gitignored），
因此新 clone 第一次构建需要本机安装 DevEco Studio。真机或发布分发若要求
华为签发的 profile，请在 DevEco 中配置自动签名并替换 `build.profile.json5`
里的 `signingConfigs`。

## 结构

```text
entry/src/main/ets/
  ability/EntryAbility.ets     启动时初始化数据库/同步并选择引导页或主页
  domain/                      模型、CivilDate、校验、字段级合并、统计（与 Go 对齐）
  data/                        RDB schema/迁移、游戏/会话仓库、操作日志、设置
  services/sync/               HTTP 传输、Asset Store 凭据、同步引擎、后端配置、冲突处理
  services/sync/file/          sync-v1 加密封装、manifest、S3 与 WebDAV 适配器、FileSyncTransport
  services/steam/              Steam 客户端、导入预览/报告、元数据、SteamGridDB
  pages/                       游戏库、详情、编辑、会话录入、时间线、统计、设置、引导
  components/                  悬浮底栏图标、状态标签、封面、卡片
  common/                      主题 token、沉浸材质、HDS 标题栏、路由参数
entry/src/ohosTest/            Hypium 测试（读取 rawfile 共享夹具）
entry/src/main/resources/rawfile/fixtures/  测试夹具（由脚本同步）
```

## 原生样式

- `HdsNavigation` + `HdsTabs` 的悬浮底栏（`barFloatingStyle`、系统材质、圆角玻璃）；
- `HdsNavDestination` + `immersiveTitleBar` 的沉浸标题栏（渐变模糊滚动效果）；
- 首次启动是**全屏引导页**（`pages/Onboarding`），完成后 `router.replaceUrl` 进入主页；
- 页面使用系统语义色与 4vp 网格，底栏内容留出 104vp 安全间距；
- 游戏详情采用"刮削墙"结构：大图 Hero + 封面海报 + 图标统计条 + 概览/记录标签页。

## 设计要点

- **本地优先**：一次编辑 = 一个 RDB 事务（业务行 + `change_operations` 行）；UI 不等待网络。
- **离线队列**：`uploaded_at IS NULL` 即待上传；同步失败只记录错误。
- **字段级合并**：与 `internal/domain` 相同的版本比较；未知字段保存在 `extra_fields`。
- **凭据**：同步令牌只进系统 Asset Store，不进数据库、日志或同步数据。
- **统计口径**：导入时长永远不参与日期维度；空数据时显示引导。
- **主题与对比度**：表面色走 `resources/base|dark/element/color.json` 的语义资源，按钮、输入框、
  标签、状态与热力图在深浅色下都保持可读；无意义的禁用态改为"可点击并给出校验提示"。
- **详情概览**：关于卡片 + 双列信息格 + 标签/类型胶囊；Steam 元数据与艺术图入口集中在独立卡片。
- **记录游玩**：新建会话使用半模态底部卡片（游戏/日期、时长步进器、精确时间、备注），
  编辑历史会话仍使用完整页面；时长加减按钮使用系统符号图标 + 高对比底色。

## Steam 导入（阶段 6）

- 设置页填写 SteamID64 与 Web API Key（Key 只进 Asset Store），先预览再确认导入。
- 去重、标题保护（`steam_title_at_import`）、已删除不复活、用户字段不被覆盖。
- 详情页按需拉取商店元数据（7 天缓存），提供 SteamDB 外链。
- 可选 SteamGridDB：更换封面/横幅，选择随同步数据同步；无 Key 时使用 Steam 官方图。

## 统计仪表盘（阶段 7）

- 区间预设、趋势粒度、汇总、阶段对比、趋势柱状图、日历热力图、连续天数、排行、平台、状态、
  分组统计与待玩 backlog 曲线，与 macOS 使用同一套数字和区块顺序。
- 统计一次计算后缓存；排行/分组分页；大范围自动按周/月并提示。

## 当前状态（阶段 7）

已完成：本地游戏库、详情、手动会话、时间线、基础统计、设置、引导；Go 服务、S3 与 WebDAV 三种后端；
客户端加密、快照引导、后端切换确认与冲突处理；Steam 导入（预览/报告/按需元数据）与可选的
SteamGridDB 封面/横幅选择。

`ohosTest` 读取 `rawfile/fixtures/file-sync/`，逐字节验证与 Go/Swift 相同的加密向量与 manifest checksum，
再用内存对象存储跑双设备 push/pull、分页、口令错误、块损坏与快照引导。

后续阶段：稳定性与发布准备（阶段 8）。

## 已知限制（阶段 6）

- 每个加密对象独立使用 PBKDF2（600k 次）；库很大时首同步会按对象数量线性变慢。
- 远端快照只保留最新 3 份索引；更早的密文对象不会主动删除。
- 后端切换需要确认，确认后清空游标但保留本地库与待上传操作。
- Steam 不提供历史逐次会话，导入时长不参与日期维度统计。
- SteamGridDB 为可选第三方服务，失败时回退 Steam 官方图；不批量预取、不下载素材。
- 统计区间为固定预设，热力图固定 53 周窗口；自定义日期范围在后续版本提供。
