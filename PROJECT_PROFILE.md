# 项目定位卡

- **项目名**：ai-usage-dashboard
- **一句话目标**：本机只读的多供应商 AI 额度、Token 用量、缓存命中率与消耗预测面板（macOS 原生菜单栏应用 + 按需本机 Web 面板）。
- **状态**：`active`
- **责任面**：`R2` 对外分发 / 隐私敏感
  - 具体失败后果：面向公开发布（GitHub Releases），且触及本机只读日志、Chrome Safe Storage、macOS 钥匙串与可选 SSH 同步边界；一旦出现凭据泄漏、越权写第三方文件或签名产物污染，影响不可逆。
- **运行面**：`S1` 单机常驻（桌面应用）+ 按需本机进程（Web 面板）
  - 部署单元与常驻进程：Apple Silicon macOS 15+ 原生菜单栏应用与 WidgetKit 扩展；Node.js 24+ 零依赖本地 Web 服务（默认仅监听 `127.0.0.1:8610`，按需手动启动）。
- **数据面**：`D1` 需备份
  - 存储、备份与恢复：本机 SQLite（`~/Library/Application Support/AIUsage/usage.sqlite`，含长期统计与 30 天额度历史归档）与本地 `UserDefaults`/钥匙串；原会话日志过期清理后无法完整重建。应用内提供在线只读导出备份（`0600`），完整备份、核验与恢复步骤见 [docs/PRIVACY_AND_SECURITY.md](docs/PRIVACY_AND_SECURITY.md) 与 [docs/MACOS_APP_ACCEPTANCE.md](docs/MACOS_APP_ACCEPTANCE.md)。
- **协作面**：`C0` 个人维护（配合多 Agent 协作）
  - 维护者与审查方式：单一主维护者；功能改动在特性分支开发并经本地构建与实机验收后快进合入 `main`；高风险改动引入独立只读审查。
- **交付形态**：macOS arm64 安装镜像（`AIUsage-<版本>-macOS-arm64.dmg` + `SHA256SUMS`）与源码启动的本地 Web 面板。
- **真实使用者或消费者**：作者日常使用 + GitHub 公开仓库下载者。
- **关键故障**：误改第三方登录态/数据库、凭据或个人信息落盘/进提交历史、跨机同步拉取非白名单文件、长时运行内存泄漏或小组件快照失效。
- **当前高成本组件及消费者**：
  - `SQLite`（本地持久化聚合、30 天额度采样与增量游标）
  - `WidgetKit` 扩展（桌面大/中/小组件只读展示）
  - `SSH + rsync` 只读远程同步（消费端：多机汇总统计用户，默认关闭、零后台连接）
  - 本地发布链 `macos/build.sh` 与 `scripts/release.sh`（消费端：GitHub Release 公开分发）
- **明确不引入的组件**：
  - 第三方 npm / SwiftPM 运行时依赖（坚持纯标准库 + 系统框架，守住零遥测与可审计边界）
  - 服务器数据库（Postgres/Redis）、消息队列、常驻云端后端、自建遥测服务或常驻本地 OTLP 监听端口（Codex 原生性能遥测已通过只读 `rollout` + `logs_2.sqlite` 满足需求，无需修改第三方 `[otel]` 配置）
  - Docker / NAS 自动部署流水线（非服务器常驻服务，镜像仓库仅只读同步）
  - 长期入库的浏览器 E2E 测试套件
- **分支、远端与验证边界**：
  - 主分支 `main` 仅接受已验证提交（优先快进合并）；`origin`（GitHub 公开仓）为权威主仓（canonical），可选只读镜像禁用推送且不执行 CI。
  - 验证入口：Web 端 `npm test`，macOS 端 `swift test`、`macos/build.sh`（含 Release 编译、签名校验与 `--smoke-test`）、`--ui-check`、`python3 scripts/check-privacy.py`；发布使用 `scripts/release.sh prepare` 与 `draft`，一次构建并复用已验收 DMG。
- **下一次复核触发条件**：出现外部持续 PR 贡献者（升级协作面）、引入付费公证/自动更新渠道、重构超大 Swift 视图文件、或新增高敏数据源/数据库 schema 迁移时。

## 例外记录

### 例外 1：暂不启用远端 CI 工作流

- **项目**：ai-usage-dashboard
- **规则**：有共享或公开分发时优先评估最小 CI 门禁
- **原因**：当前为 C0 个人维护，桌面产物强依赖本机 Apple Silicon + Xcode + 实机钥匙串/小组件验收，`scripts/release.sh` 已在干净归档中串行执行双端测试、DMG 打包、签名核验与隐私扫描；另起远端 macOS runner 维护成本高于收益。
- **当前范围**：全仓库（无 `.github/workflows/` 与 `.forgejo/workflows/`）
- **风险**：若未来接收外部 PR，无法在 GitHub 页面自动拦截 `npm test` 或隐私回归。
- **负责人**：项目主维护者
- **复核/到期条件**：收到首个外部代码 PR，或切换为多人协作（C1/C2）时复核。
- **收敛计划**：触发时仅补一条极薄的 `.github/workflows/ci.yml`（PR/push 只跑 `npm test` 与 `scripts/check-privacy.py`，不含发布与密钥）。

### 例外 2：SwiftUI 视图与状态层存在超大单文件

- **项目**：ai-usage-dashboard
- **规则**：避免高 churn 大文件持续膨胀
- **原因**：`Settings.swift`、`MainView.swift`、`Dashboard.swift`、`QuotaCards.swift` 均超过 1500 行，当前工作稳定且处于收尾维护期，为“整齐”强拆会引入无谓回归风险。
- **当前范围**：`macos/Sources/AIUsage/` 四个核心文件
- **风险**：后续新增独立大页面或重构设置页时，局部改动上下文偏大、diff 审阅成本上升。
- **负责人**：项目主维护者
- **复核/到期条件**：下一次对设置页、主窗口或额度卡片做跨模块大功能改版时。
- **收敛计划**：在自然重构点按视图职责拆分（例如把 `QuotaForecastWorkspace` 拆至独立 `QuotaForecastView.swift`，将设置分区拆分至子文件），不在小修中顺带重构。

## 下一个收敛动作

1. 保持 `v1.4.x` 维护期轻量收敛，不提前堆砌 CI、依赖或新存储层；
2. 下次做功能性迭代（而非小修）时，优先在自然重构点将 `QuotaForecastWorkspace` 等独立工作区从大文件中拆出。
