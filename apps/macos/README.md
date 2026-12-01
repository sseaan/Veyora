# Veyora for macOS

SwiftUI 客户端，最低 macOS 26。使用 SwiftPM 构建，不依赖 `.xcodeproj`。

## 构建与测试

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

swift build           # 编译
swift test            # 核心层测试（读取 /tests/fixtures）
./Scripts/build-app.sh # 生成 build/Veyora.app
open build/Veyora.app
```

## 结构

```text
Sources/
  VeyoraCore/         平台无关核心（可被测试直接引用）
    Domain/           模型、校验、字段级合并（与 Go 参考实现对齐）
    Store/            SQLite、迁移、操作日志、冲突
    Sync/             SyncTransport、HTTP 传输、同步引擎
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
```

## 设计要点

- **本地优先**：每次编辑在一个 SQLite 事务里同时写业务行和 `change_operations` 行；UI 不等待网络。
- **字段级合并**：与 `internal/domain` 相同的版本比较规则；未知字段保存在 `extra_fields` 并在下次 push 原样带回。
- **离线队列**：`change_operations.uploaded_at IS NULL` 即待上传；同步失败只记录错误，不阻塞编辑。
- **凭据**：同步令牌只存 Keychain（service `dev.veyora.app`），不进数据库、日志或同步数据。
- **统计口径**：导入时长永远不参与日期维度；空数据时显示引导而不是零值图表。
- **视图**：游戏库支持列表（模糊 Hero 背景）与卡片（封面铺满，2/3 列）；详情页为
  刮削墙布局（模糊背景 + 海报 + 图标统计条 + 概览/记录标签页）。

## 已知限制（阶段 3）

- Steam 导入（阶段 6）与 S3/WebDAV（阶段 5）尚未接入，设置页显示占位说明。
- 完整统计仪表盘（热力图、时段对比、标签/年份分组）在阶段 7 扩展；当前提供总量、趋势、连续天数、排行与状态分布。
- 同步冲突处理提供"保留本地/保留远端/已手动合并"，尚无逐字段手动合并编辑器。
