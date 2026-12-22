# AI Usage Dashboard

在菜单栏看剩余额度，在主窗口追踪 Token 用量、缓存命中率和估算费用。支持 Codex、Antigravity、DeepSeek 和 Gemini 网页版。

[安装 macOS 应用](#macos-原生应用) · [启动 Web 面板](#web-面板) · [数据与隐私](docs/PRIVACY_AND_SECURITY.md) · [更新记录](CHANGELOG.md)

![macOS 总览，左侧查看各账号额度，右侧查看七天用量趋势与模型统计](docs/images/overview.png)

*本页截图均取自实际界面，账号、时间、额度、用量和费用已替换为示例数据。*

## macOS 原生应用

适用于搭载 Apple Silicon 的 Mac，需要 macOS 15 或更高版本。无需安装 Node.js 或启动 Web 服务。

1. 在仓库的 Releases 页面下载 `AIUsage-<版本>-macOS-arm64.dmg`，用同页的 `SHA256SUMS` 核对文件。
2. 退出旧版，将 AIUsage 拖入“应用程序”，推出镜像后打开应用。
3. 应用常驻右上角菜单栏。要添加小组件，右键桌面，选择“编辑小组件”，搜索 AI Usage。

本机临时签名，未经 Apple 公证。系统可能拦截下载的应用。请确认来源可信，也可以按[构建说明](docs/MACOS_APP_ACCEPTANCE.md)自行编译。

### 菜单栏与桌面小组件

在菜单栏切换账号，查看各时间窗口的剩余额度和重置时间。桌面小组件可单独显示常用来源，也可以并排比较多个账号。

<p align="center">
  <img src="docs/images/menu.png" width="27%" alt="菜单栏额度面板，显示不同供应商的剩余额度和余额">
  <img src="docs/images/widgets.png" width="69%" alt="大、中、小三种桌面小组件，低额度时显示警告">
</p>

### T3 多账号实时额度

可选功能，默认关闭。先在本地配置中填写每个账号的 `emailHash`，再到 macOS「数据来源」开启「T3 多账号实时额度」。Web 面板有[独立开关](docs/WEB.md#反重力多账号配置)。不使用 T3 时仍可通过独立的 `agy` CLI 查询。

开启后会将匹配的 T3 登录文件临时复制到独立目录，调用官方 CLI 查询额度，可能触发 OAuth 续期。请先阅读[凭据处理说明](docs/PRIVACY_AND_SECURITY.md#t3-实时额度)。

### 远程机器只读同步与额度预测

- **远程机器只读同步（SSH）**：可选配置 WSL、Linux 或另一台 Mac，通过系统免密 SSH 或钥匙串保存的 SSH 密码单向只读拉取 Codex 与 Antigravity 会话日志，绝不拉取任何登录凭据或私钥。支持在「总览」「用量分析」「请求记录」「性能」四页按来源机器切换筛选，详见[隐私边界说明](docs/PRIVACY_AND_SECURITY.md#远程机器只读同步ssh)。
- **额度消耗分析与预测**：侧边栏独立「额度预测」页结合 30 天额度采样与本地近 30 天个人 24 小时活跃习惯，分别对 5h 窗口（EWMA 活跃斜率）与 7d 周额度（逐小时作息推演 + 安全日预算）输出耗尽预测与趋势曲线。

### 用量分析

按时间范围、供应商或模型筛选，查看输入与输出 Token、缓存命中率和估算费用。估算金额按 API 参考价格计算，实际扣费以供应商账单为准。

![用量分析，展示五小时趋势、供应商汇总与模型明细](docs/images/analysis.png)

## Web 面板

需要 Node.js 24 或更高版本。下载源码后在仓库根目录运行，无需安装 npm 依赖。

```sh
npm start
```

访问 <http://127.0.0.1:8610>，在终端按 Ctrl+C 停止。配置、数据源和平台限制见 [Web 使用说明](docs/WEB.md)。Release 只提供 macOS 安装包。

两端可以同时使用，但可能重复查询额度。各自的历史和缓存不会完整同步，退出其中一端不会停止另一端。

![Web 面板，展示额度、缓存命中率与各模型用量](docs/images/web.png)

## 本地隐私与安全声明

**本地存储，无项目方遥测。** 采集到的用量、额度、配置和账号别名只保存在本机。本工具不会修改 Codex、Antigravity、CC Switch、OpenCodex 或 Chrome 的原始配置、数据库与登录态。

- 开启价格与汇率同步后，原生应用会请求 LiteLLM 公开价格表及汇率服务。额度查询使用你启用的数据源，例如 `gemini.google.com`、`api.deepseek.com`，或由本机已登录的 `codex`、`agy` CLI 发起查询。不会向项目方或第三方服务器上传统计库、会话内容或账号信息。
- Gemini 网页 Chrome Cookie 只从 Chrome Cookies SQLite 读取，并在本机内存中借助钥匙串 `Chrome Safe Storage` 解密，仅用于查询 `gemini.google.com`。Cookie 不落盘、不写数据库、不进日志和桌面小组件。原生应用的手动 Cookie 只保存在本应用钥匙串项中。
- T3 账号归属只在内存中把邮箱转为小写 SHA-256 并与本地配置比对，不保存、不展示明文邮箱或 OAuth Token。
- 不将提示词、模型回复、代码正文、工具内容、明文 Cookie、原始邮箱或 OAuth Token 写入统计数据库。
- Web 面板默认只监听 `127.0.0.1:8610`。显式开启局域网访问后没有登录认证，仅限受信任网络使用，不要暴露到公网。

完整的数据落盘边界、Cookie 读取细节、出站目标核验、备份与彻底清除指南见 [本地数据隐私与安全声明](docs/PRIVACY_AND_SECURITY.md)。

## 开源许可

项目代码使用 [MIT 许可](LICENSE)。供应商图标来源和许可见[第三方声明](THIRD_PARTY_NOTICES.txt)。各品牌商标归相应权利人所有。
