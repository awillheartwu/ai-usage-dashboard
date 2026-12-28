# AGENTS.md

本文件面向维护者与协作 Agent，约束日常开发、测试边界、隐私检查与发布闸门。项目定位与架构取舍见 [PROJECT_PROFILE.md](PROJECT_PROFILE.md)。

## 仓库结构

- `macos/`：Apple Silicon macOS 15+ 原生菜单栏应用（`Sources/AIUsage`）、核心采集/统计/预测库（`Sources/UsageCore`）、WidgetKit 扩展（`Widget`）与 Swift 测试（`Tests/UsageCoreTests`）。
- `src/` & `public/` & `server.mjs`：Node.js 24+ 零依赖本地 Web 面板（默认监听 `127.0.0.1:8610`）。
- `test/`：Node 原生测试（`npm test`）。
- `scripts/`：本地隐私预检（`check-privacy.py`）与发版流水线（`release.sh`）。
- `docs/`：隐私安全声明、Web 说明、macOS 实机验收清单与发布说明。

## 工程红线

1. **零第三方运行时依赖**：Swift 侧仅使用系统框架与 `sqlite3`；Node 侧仅使用内置模块，不引入 `node_modules` 或外部 SDK。
2. **100% 本地只读边界**：严禁修改 Codex、Antigravity、CC Switch、OpenCodex、Chrome 或 T3 Code 的原始配置、数据库与登录态。严禁将提示词、回复正文、Cookie、API Key、原始邮箱或 OAuth Token 写入 SQLite、偏好设置、日志或小组件快照。
3. **开源仓库隐私隔离**：所有入库代码、测试、文档与提交说明严禁包含真实用户名、个人邮箱、本机绝对路径、私有域名/内网 IP、凭据或真实用户数据。本地配置（`monitor.config.json`、`.cache/`、`*.sqlite*`）必须保持在仓库外或忽略目录。
4. **文档预算**：新增文档前先搜索现有 `docs/`；临时分析、过程台账与交接稿放在 `.cache/` 等忽略目录，不入库。

## 验证与测试节奏

- **日常改动**：只跑与改动直接相关的最小静态检查/构建（Swift 改动跑 `cd macos && swift build`；Node 改动跑对应定向 `node --test <file>`），不默认新增测试或反复跑全量套件。纯 UI 间距/布局改动不写单测，用构建 + `--ui-check` + 实机核对验证。
- **窄例外**：涉及不可逆数据操作/迁移、安全与隐私脱敏边界、并发锁或已确认的高危缺陷时，补最小复现或目标回归测试。
- **版本收尾 / 发布前**：
  1. 完整检查：`npm test`、`cd macos && swift test`、`bash macos/build.sh`（Release 编译 + `codesign --verify --strict --deep` + `--smoke-test`）；UI 改动额外跑 `--ui-check`。
  2. 隐私复检：执行 `python3 scripts/check-privacy.py` 与 `git diff --check`；确认本地 `git config user.email` 使用获准公开的 noreply 邮箱。
  3. 产物发布：经人工实机验收并获明确授权后，按 `scripts/release.sh prepare` → 验收 DMG → `scripts/release.sh draft OWNER/REPO` 复用同一产物发布。

## 分支与外部动作闸门

- 新改动从 `main` 切特性分支开发，人工验收通过后优先快进合入 `main`。
- 未经用户明确授权，严禁合并 `main`、`git push`、打 tag、创建 Release 或覆盖本机 `/Applications/AIUsage.app`。
- `origin`（GitHub）为权威主仓；可选只读镜像禁用推送且不执行 CI，推送后使用 `git ls-remote origin` 核对远端引用。
