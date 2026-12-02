# 变更记录

## 1.0.0

### 领域与协议
- `Game` / `PlaySession` / 变更操作 / 冲突记录 / 向量游标；字段级合并与墓碑。
- `sync-v1` 加密对象格式、manifest 规范化 checksum、快照与 S3/WebDAV 语义。
- Steam 导入映射、标题保护、按需元数据与 SteamGridDB 艺术图契约。
- 跨端共享夹具：合并、统计、加密向量、Steam 决策、仪表盘。

### 客户端
- macOS（SwiftUI）与 HarmonyOS（ArkUI）本地库、详情、逐次会话、时间线、统计、设置、引导。
- 三种同步后端：Go 服务、S3、WebDAV；客户端加密、条件写入、快照引导、后端切换确认。
- Steam 导入：预览、去重、报告、按需元数据、SteamDB 外链。
- 可选 SteamGridDB 封面/横幅选择，随同步数据同步。
- 统计仪表盘：区间预设、趋势、热力图、连续天数、阶段对比、排行、分组、backlog 曲线。
- HarmonyOS 深浅色主题、对比度修复、底部卡片记录会话。
- macOS 应用图标：`Resources/AppIcon.icns` 由 `docs/images/icon.png` 生成，Dock、Finder 与 DMG
  不再显示通用图标；`Scripts/make-icon.sh` 可在素材更新后重新生成。

### 修复
- macOS 统计页：日历热力图按可用宽度缩放格子（3–10pt），不再把 `NavigationSplitView` 撑到窗口
  之外（侧边栏图标、汇总卡片和图表被裁切）；内容与其他页面一致居中，区间对比日期不再换行。

### 服务端
- Go 单实例服务：SQLite 操作日志、个人令牌认证、幂等 push/pull、设备管理、Docker 部署。

### 发布准备
- 隐私、备份、升级/回滚、已知限制文档；迁移/离线和导入失败测试。
- 已知限制见 `docs/release.md` §7。
