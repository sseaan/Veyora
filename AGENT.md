# AGENT.md — Veyora 维护标准

本文是修改 Veyora 的固定流程与验收标准，面向人类维护者和自动化代理。**任何改动都必须遵守这里的顺序与边界**；如果某条规则需要打破，先在 PR/提交说明中写明原因。

---

## 1. 项目地图

| 路径 | 职责 | 可依赖的契约 |
| --- | --- | --- |
| `contracts/` | 唯一契约：字段、枚举、版本比较、错误码、`sync-v1` 文件格式、Steam/SteamGridDB 规则 | —（这是源头） |
| `internal/domain` | Go 参考实现：模型、校验、字段级合并、物化 | `contracts/domain`、`contracts/sync` |
| `internal/stats` | Go 参考实现：统计口径 | `contracts/sync/statistics.md` |
| `internal/syncfile` | Go 参考实现：加密对象封装、manifest 规范化、路径 | `contracts/sync/sync-v1-file-format.md` |
| `internal/steam` | Go 参考实现：Steam 映射、标题保护、元数据合并 | `contracts/steam/import-mapping.md` |
| `services/sync-server` | Go 自部署服务（SQLite 操作日志、令牌） | `contracts/sync/sync-protocol.md` |
| `apps/macos` | SwiftUI 客户端；`VeyoraCore` 可单测 | `contracts/` + `tests/fixtures/` |
| `apps/harmonyos` | ArkTS/ArkUI 客户端；`ohosTest` 读取 rawfile 夹具 | `contracts/` + `tests/fixtures/` |
| `tests/fixtures` | Go / Swift / ArkTS 共用的验收数据 | 由 `tests/fixtures/gen` 生成 |
| `docs/` | 架构、部署、隐私、备份、发布/回滚 | 必须与实现同步 |
| `.github/workflows` | CI 与 tag 发布 | 构建命令必须与本地脚本一致 |

`PLAN.md` 只用于本地规划，不随发布提交；对外承诺以 `docs/release.md`、`README.md` 和 `contracts/` 为准。

---

## 2. 黄金规则

1. **契约先行**：字段、排序、错误码、文件格式只在 `contracts/` 定义。代码与文档冲突时，先修契约，再改实现。
2. **三端一致**：Go 参考实现、Swift、ArkTS 对同一夹具必须得到完全相同的数字与合并结果。禁止"只改一端、以后再对齐"。
3. **本地优先**：任何用户编辑先落本地事务（业务行 + 操作日志）；网络失败只更新同步状态，不阻塞 UI，不删除本地数据。
4. **不伪造数据**：导入时长不生成日期、不生成会话、不推断"已完成"；统计不用 0 填充空图表。
5. **凭据不出本机安全存储**：Steam Key、S3 Secret、WebDAV 密码、同步令牌、同步口令只进 Keychain / Asset Store；不进数据库、日志、报告、导出或同步对象。
6. **不静默覆盖**：文件后端条件写入 + 写后回读；后端切换需要确认；冲突保留败方值。
7. **迁移只增不改**：新增迁移，不改历史迁移；高版本数据库拒绝旧二进制。
8. **签名提交，不伪造签名**：提交只使用 YubiKey 上的 GPG 签名密钥；**禁止生成/使用软件 GPG 密钥**代为签名。Initial root commit 保持未签名（与远端一致）。
9. **不擅自 push / 改写远端**：本地历史重写、force-push、删除远端分支前必须得到用户明确同意。
10. **不留开发阶段信息**：UI 与发布文档不出现"阶段 X""0.1.0 测试版"等表述；版本号统一维护（见 §12）。

---

## 3. 开发环境与命令

```bash
# Go（领域/统计/文件格式/服务端）
gofmt -l internal services tests/fixtures/gen
go vet ./...
go test ./...

# 重新生成共享夹具（改动领域/统计/Steam 夹具后必须执行）
go run tests/fixtures/gen/main.go

# macOS
cd apps/macos
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
./Scripts/build-app.sh            # build/Veyora.app（ad-hoc 签名）
VERSION=1.0.0 BUILD_NUMBER=42 ./Scripts/build-app.sh

# HarmonyOS（需要 DevEco Studio）
cd apps/harmonyos
./Scripts/build.sh                # unsigned HAP
./Scripts/test.sh                 # 构建 + 安装 + 模拟器/设备夹具测试
./Scripts/sync-fixtures.sh        # 把 tests/fixtures 同步到 rawfile
```

CI 使用同一套命令（见 `.github/workflows/ci.yml`）。如果改了构建方式，必须同时更新本地脚本、CI 与 `README.md`。

---

## 4. 契约变更流程（固定顺序）

1. 修改 `contracts/` 下的 schema/markdown，写清兼容性（新增可选字段 vs 破坏性变更）。
2. 修改 Go 参考实现（`internal/*`），补单元测试。
3. 修改 macOS（`VeyoraCore` + UI）与 HarmonyOS（`domain` + `data` + UI），保持字段名、排序、错误码一致。
4. 更新 `tests/fixtures/gen/main.go` 并**重新生成**夹具；不要手改生成后的 JSON。
5. 三端测试全绿：`go test ./...`、`swift test`、`./Scripts/test.sh`。
6. 更新 `README.md` / `docs/*` 中受影响的描述。

### 字段与兼容性

- 新增字段：优先可选 + nullable；旧客户端必须原样保留未知字段（`extra_fields` / `extra`）。
- 破坏性变更：提升 `schemaVersion`，写迁移文档；客户端与服务端拒绝高于自身的版本。
- `fieldVersions` 必须与 payload 键一一对应；删除/恢复都占用逻辑时钟。
- `contracts/` 中任何错误码变更都要同步三端 UI 分支。

---

## 5. 数据、迁移与存储

- 客户端 schema 当前为 **2**（`Migrations.latestVersion` / `Database.DATABASE_VERSION`）。
- 新迁移：
  - Swift：在 `Migrations.all` 追加一个数组，按顺序执行，`user_version` 自动推进。
  - ArkTS：增加 `DATABASE_VERSION` 与 `migrateVN`，`ALTER TABLE` 必须幂等可重入（失败时可重试）。
  - 迁移测试：至少覆盖 v1→最新，验证游戏/会话/游标/outbox 不丢。
- 不允许在迁移中重命名/删除历史列；需要新结构时新增列并在读取层兼容旧值。
- 本地表只存本机需要的字段；跨设备数据必须走变更操作，而不是直接复制数据库。
- 删除一律墓碑；恢复是 `deletedAt: null` 的新版本，旧版本不能复活记录。

---

## 6. 同步规则

- 每个实体写入 = 同一事务中的业务行 + `change_operations` 行；`opId` 幂等。
- 每设备独立 `sequence`，游标是 `{deviceId: maxSequence}`；合并后 `clock.observe(max)`。
- 字段级比较：counter 大者胜；相等且设备不同 => 并发，按 deviceId 字典序，败方写入 `ConflictRecord`。
- 先本地提交整批，再持久化游标；崩溃重放必须安全。
- 所有后端共用同一语义：
  - Go：令牌、幂等 push/pull、分页、`hasMore`。
  - S3/WebDAV：加密不可变块、条件写 manifest、写后回读 revision、快照引导、断点续传。
- 文件格式改动必须同时更新 `internal/syncfile`、Swift `SyncCrypto/FileManifest`、ArkTS `Crypto/Manifest` 与 `tests/fixtures/file-sync`，并保持**逐字节**一致。
- 同步口令只在本机安全存储；忘记口令不得删除本地数据。

---

## 7. Steam 与 SteamGridDB

- 凭据：SteamID 存本地设置；API Key 只进安全存储；请求串不写日志（含 Key 的 URL 也不能记录）。
- 导入：先预览（不写入），再确认；`steam:<appid>` 去重；已删除不复活；用户字段永不被导入覆盖。
- 标题保护：`steam_title_at_import` 标记；标记缺失视为"未知"，按保护处理。
- 元数据：只在详情页按需请求 `appdetails`，7 天缓存；空结果不覆盖已有值；`appdetails` 失败不修改记录。
- SteamDB：只提供外链，不抓取、不进入数据模型。
- SteamGridDB：仅文档化端点，24h 内存缓存、≥300ms 串行、429 退避；选择写入 `coverArtURL` / `heroArtURL` / 归属字段；失败回退 Steam 官方图；不下载/打包素材。

---

## 8. 统计规则

- 数据源：未删除游戏 + 未删除且游戏存在的会话；导入时长单独计入总额。
- 日期维度（热力图/趋势/连续）只使用手动会话的 `playedOn`。
- 仪表盘一次性计算并缓存（`StatsDashboard` / `computeStatsDashboard`）；不要在 View 渲染时重复计算。
- 范围保护：日粒度 >120 天自动按周、周 >3000 天按月、趋势最多 4000 天、热力图固定最近 371 天；必须向用户提示。
- 待玩曲线是推算值，UI 必须标注；排行/分组分页默认 10/8。
- 空状态：无游戏、只有导入时长、区间无会话、单日数据分别处理；不得用零值伪造图表。

---

## 9. UI 约定

### HarmonyOS

- 颜色走 `resources/base|dark/element/color.json` 的语义资源（`CHIP_BG`、`CARD_ALT_BG`、`DANGER_*`、`HEAT_*`、`SHEET_*`），禁止新增"浅色写死"的背景。
- 按钮不使用无意义的 `.enabled(false)` 压暗；保持高对比，点击时校验并给出可读提示。
- 新建会话使用 `SessionCreateSheet` 底部半模态卡片；编辑历史会话保留完整页面。
- 时长步进器使用系统符号 `sys.symbol.minus/plus`，不要用 `−`/`＋` 字符。
- 新增页面必须检查浅色/深色、小屏与键盘弹出场景。

### macOS

- SwiftUI + `VeyoraCore`；核心逻辑不得依赖 UI。
- 颜色使用语义样式或 `Palette`；图表使用 Swift Charts，数字必须与统计参考实现一致。
- 新增设置项时同时考虑 Keychain、断开/切换后端与错误提示。

---

## 10. 测试矩阵

| 范围 | 命令 | 要求 |
| --- | --- | --- |
| 领域/统计/文件格式/服务端 | `go test ./...` | 全部通过 |
| 加密/manifest/合并/迁移/Steam/统计 | `cd apps/macos && swift test` | 全部通过（LiveServerTests 无服务时跳过） |
| HarmonyOS 夹具/同步/Steam/仪表盘 | `cd apps/harmonyos && ./Scripts/test.sh` | API 23 模拟器或设备通过 |
| 手工冒烟 | 冷启动 → 新建游戏 → 记录会话 → 统计 → 设置 | 无崩溃、空状态正确 |

修改以下内容必须补测试：

- 契约字段/排序/校验/合并；
- 数据库迁移；
- 同步离线、冲突、幂等、损坏对象、错误口令；
- Steam 失败路径（无效 Key、私有资料、空库）不修改本地数据；
- 统计边界（空数据、跨月、跨年、删除/恢复）。

夹具只能由 `tests/fixtures/gen/main.go` 生成；提交前确认三端读取的是同一批字节。

---

## 11. 发布流程

1. **版本**（当前 1.0.0）：
   - `services/sync-server/main.go` 的 `Version`
   - `apps/harmonyos/AppScope/app.json5` 的 `versionName`（`versionCode` 同步调整）
   - `apps/harmonyos/entry/oh-package.json5` 的 `version`
   - 两端设置页版本文案
   - `README.md`、`CHANGELOG.md`、`docs/release.md`
2. 更新 `CHANGELOG.md` 的版本段落；Release workflow 会把它嵌入 Release notes。
3. 打 tag：`v1.0.0`（建议 signed tag）。
4. `.github/workflows/release.yml` 会构建：
   - Go 服务 linux/darwin × amd64/arm64
   - macOS `zip` + `dmg`（ad-hoc 签名）
   - HarmonyOS unsigned release HAP
   - `SHA256SUMS.txt`
5. 发布前确认：
   - `README`/`docs` 无开发阶段信息；
   - 产物不含 `.sign/`、数据库、令牌或测试数据；
   - HarmonyOS HAP 为 unsigned，README 已说明如何签名；
   - macOS 包未公证，README 已说明首次启动方式。

---

## 12. 提交与签名规范

- 提交前缀：`feat(scope):`、`fix(scope):`、`test:`、`docs:`、`ci:`、`chore:`。
- **所有提交使用 YubiKey 的 GPG 密钥签名**（签名子密钥 `3DDE4B7704AB91A9`，触摸策略 On）。
  - 不使用软件生成的 GPG/SSH 密钥代为签名。
  - Initial root commit 保持未签名，以便与远端初始提交一致；其余提交全部签名。
  - 签名需要 PIN + 触摸；批量重写会需要多次触摸，执行前先告知用户。
- 不擅自 `push`、`push --force`、改写共享历史或删除远端分支；先确认。
- 本地备份分支（如 `backup/pre-signing-*`）保留到用户确认后再删除。
- 提交前检查 `git status` 只包含预期文件；不提交 `PLAN.md`、构建产物、`.sign/`、数据库或截图临时文件。

---

## 13. 安全与隐私检查

- 新增网络请求前先回答：发往哪里、发什么、失败如何降级、是否可能包含凭据。
- 凭据不进入日志/错误消息/报告/导出/同步对象；错误消息只保留状态码与可读原因。
- 新增第三方服务必须更新 `docs/privacy.md`、`README.md`，并确认其条款与限流。
- 不引入遥测、广告、崩溃上报或"匿名使用统计"。
- S3/WebDAV 远端必须是密文；不得为调试关闭加密或把口令写入文件。

---

## 14. 常见坑

1. **PBKDF2 成本**：每个对象独立 salt + 600k 迭代；不要为性能偷偷降低迭代或复用 nonce。缓存只放内存。
2. **manifest checksum**：不能依赖各语言 JSON 编码器；必须使用 §3.1 的规范化形式（排序键、只转义 `"` `\` 与控制字符）。夹具 `file-sync/manifest.json` 是裁决者。
3. **文件块不可变**：同一路径重复写入要校验已存在内容；不要"修复"块文件。
4. **WebDAV 条件头**：不是所有服务器都支持；必须靠写后回读 revision 兜底。
5. **日期边界**：`playedOn` 是民用日期；周从周一开始（Swift `firstWeekday=2`，ArkTS `firstWeekday=1`）；不要把 UTC 时间戳当日。
6. **导入与用户字段**：Steam 导入会反复运行；任何"看起来更新"的值都要先判断是否属于导入字段。
7. **统计口径**：导入时长不参与任何日期维度；空数据不得显示 0 值图表。
8. **HarmonyOS 符号**：不要用 Unicode `−`/`＋` 造按钮；使用 `sys.symbol.*`。
9. **签名**：不要用软件密钥替代 YubiKey；不要为了省触摸而跳过签名。
10. **CI Harmony**：`setup-ohos` 的 SDK 版本与本地不同；CI 会把 `targetSdkVersion`/`modelVersion` 对齐到 26.0.0，修改构建配置时同步更新工作流。

---

## 15. 完成定义（每次改动）

- [ ] `contracts/`（若涉及）、参考实现、两端客户端与夹具一致。
- [ ] `go test ./...`、`swift test`、`./Scripts/test.sh` 全绿。
- [ ] 数据库迁移有测试，旧数据不丢。
- [ ] 离线/错误/空状态路径已考虑。
- [ ] 文档（README/docs/privacy/backup/release）同步更新。
- [ ] 提交已用 YubiKey 签名；没有未确认的远端改写。
- [ ] `git status` 干净（除用户本地文件）。
