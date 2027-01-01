# 本地数据隐私与安全声明

本声明适用于本仓库的 macOS 原生应用（`macos/`，`AIUsage.app`）与本地 Web 面板（`server.mjs`）。它描述当前实现的数据流、磁盘落盘边界与核验方法，不适用于第三方修改版本或自行重新打包的构建。最后复核日期为 2027-01-01。代码更新后，请以文末核验命令与实际源码为准。

## 一、核心承诺

- **100% 本地只读运行**。采集、去重、统计与费用估算全部在本机完成。应用只读取已有本地记录、官方额度接口返回的数据，以及可在设置中关闭的公开模型价格表与参考汇率，不接管任何 Agent 请求，不提供反向代理，不修改系统代理、DNS、hosts 或环境变量。
- **零云端上传**。本项目没有自建远端服务，也不把本地统计库、会话内容、配置、账号信息或分析结果上传到任何项目方或第三方服务器。公开价格表与参考汇率请求均为匿名只读获取，不携带任何用户数据。
- **零遥测、零埋点、零追踪**。不接入分析、崩溃上报、广告、设备指纹或远程配置 SDK。Swift 包只使用系统框架与 SQLite3，Web 面板没有 npm 依赖。
- **零外部代理接管**。不拦截、不转发、不记录 Codex、Antigravity、CC Switch、OpenCodex、Chrome 或其他软件的流量，不控制浏览器，不注入其他进程，不替代任何官方客户端。
- **绝不修改第三方原始配置与登录态**。不写入 Codex、Claude Code、Antigravity、CC Switch、OpenCodex、Chrome 的配置、会话文件、数据库、Cookie 或钥匙串项，不切换账号。Codex 0.180.0+ 原生请求级 TTFT / TPS 仅以 100% 本地只读方式解析 `~/.codex/sessions/**/*.jsonl`（及归档目录）与本机 `~/.codex/logs_2.sqlite`，不依赖 OpenCodex 代理且不修改 `~/.codex/config.toml`（若用户同时使用 OpenCodex，原生记录仍与 `oc` 记录精确去重关联）。其中读取 `~/.codex/logs_2.sqlite` 采用四路零写入只读策略（`SQLITE_OPEN_READONLY`、无 `-wal` 时或孤立 `-shm` 时强制 `immutable=1`、仅有未归并 `-wal` 时复制到受限临时快照再只读），确保绝不在 `~/.codex/` 目录新建 `-wal`/`-shm` 文件，且不将其加入 FSEvents 监听。Claude Code 额度仅以 100% 本地只读方式解析 `~/.claude.json`（及可选 `~/.cc-switch/claude-accounts/*/config/.claude.json`）中的 `cachedUsageUtilization` 缓存字段，不读取 `Claude Code-credentials` 等钥匙串项，也不向 Anthropic 发起任何网络请求。可选 T3 实时查询使用独立临时登录副本，官方 CLI 可能在其中续期。除此以外，原生应用只写自己的应用数据目录、自己的偏好设置、自己的钥匙串项、用户在保存对话框中主动选择的数据库备份导出文件（`0600` 权限），以及自己的桌面小组件快照。Web 面板只写自己的 `.cache/`。
- **在设置中可控的本地历史保留**。本地用量历史默认仅保留最近 180 天，可在设置中改为 90 天、180 天、365 天或永久保留。清理出过期记录并发生删除后会执行 SQLite `VACUUM` 回收磁盘空间，只作用于本应用自己的数据库。
- **最小必要外联**。应用只访问你启用来源对应的官方额度端点、启动本机已登录的官方 CLI 查询额度，以及获取可关闭的匿名公开模型价格表与参考汇率。外联目标见下方“出站网络目标”。

### 承诺的准确含义

- 显示额度需要向官方查询。这类请求只发往 Gemini、DeepSeek 等官方域名，或由本机已登录的 `codex`、`agy` CLI 使用其现有登录向官方查询。请求不携带本应用采集的历史事件、提示词、回复、代码正文、统计库或遥测数据。
- 模型估算单价与人民币折算除离线内置表和手动汇率外，还可选同步公开参考数据：LiteLLM 开源模型价格表，以及 Frankfurter（ECB 参考汇率）与备选 `open.er-api.com`。这类请求为匿名只读 HTTPS GET，不携带本应用采集的历史事件、提示词、回复、Cookie、账号、API Key、统计记录或任何设备标识。可在设置中关闭自动同步并回退离线内置价格表和手动汇率（默认 7.20）；同步失败时优先沿用已有缓存，无可用缓存时再回退。公开价格与参考汇率仅用于估算和界面展示，可能与官方实际计费或银行成交汇率存在差异。
- “只读”指不修改第三方源数据与配置。原生应用需要写自己的 `usage.sqlite` 与偏好设置，才能保存历史、扫描进度与用户选项。
- 本地保留期限只作用于本应用数据库中的用量历史。自动清理不会修改或删除 Codex、Antigravity、CC Switch、OpenCodex、Chrome 等第三方原始文件。
- “本地”不等于加密保险箱。`usage.sqlite` 与偏好文件受 macOS 用户账户权限保护。建议开启 FileVault 并妥善保管备份。能够访问你已解锁系统账户或拥有 root 权限的人仍可读取这些本地文件。
- CLI 子进程与 Chrome 自身由其官方实现管理网络请求和日志，本应用无法控制它们的全部网络行为。
- Web 面板显式设置 `HOST=0.0.0.0` 后会向同网段只读开放且没有登录认证。这是你主动放宽的本地网络边界，只应在受信任局域网使用，不要暴露到公网。

## 二、数据流与落盘边界

| 位置或通道 | 保存什么 | 明确不保存 |
| --- | --- | --- |
| 本地 SQLite：`~/Library/Application Support/AIUsage/usage.sqlite`（及可能存在的 `-wal`、`-shm` 文件） | 事件 ID、时间、供应商、模型名、会话标识、各类 Token 计数、账号字段（若事件带有；原生采集通常为空）、耗时与首字耗时、状态、来源、估算费用与币种。原生事件与可选导入事件的去重关联。脱敏额度快照，包括窗口名称、剩余比例、重置时间、燃烧率、预计耗尽时间、来源与账号标签、过期标记。扫描游标，包括文件指纹、偏移、`logs_2.sqlite` 主键游标与经 SHA-256 脱敏的短期（72h / 最多 4000 条）请求时序校准缓存。`records` 表还保存同步得到的公开模型价格表、公开 USD/CNY 参考汇率、来源名称与更新时间，不含用户数据。本地用量历史默认保留最近 180 天，可在设置中调整；过期事件自动清理后执行 `VACUUM` 回收空间。 | 提示词、模型回复、代码正文、工具调用与工具返回内容、原始请求体、原始日志正文（包括 `logs_2.sqlite` 原始日志文本与路径）、明文邮箱、OAuth Token、API Key、Cookie 明文、Chrome Safe Storage 密钥、密码。 |
| 本机偏好：`UserDefaults`（`local.aiusage.desktop` 的 `settings` 键） | 界面与来源偏好：启用的来源、菜单栏模式与供应商、时间范围与排序分页、外观、启用槽位、Gemini Cookie 模式、Chrome profile 名称、自定义模型价格及生效日期、手动会话归属（`provider\|session` 到账号别名）、用户选择的本地文件路径与别名、提醒与登录启动开关、显示币种（USD/人民币）、手动 USD/CNY 汇率、自动同步公开价格与汇率开关、本地历史保留期限、各数据源轮询间隔、弹窗紧凑或展开全部 AGY 账号的开关。 | DeepSeek API Key、手动 Gemini Cookie、`Cookie` 请求头、原始邮箱、OAuth Token、会话正文。 |
| macOS 钥匙串 | 本应用自己的 Generic Password 项。`local.aiusage.deepseek` / `balance` 保存你主动配置的 DeepSeek API Key。`local.aiusage.gemini` / `manual` 保存你主动粘贴的手动 Gemini Cookie。两者只在刷新时读入内存。 | 已采集的用量、会话、日志或邮箱。不创建、不修改、不导出 `Chrome Safe Storage`。只有你启用 Chrome 自动读取时，才通过系统钥匙串只读申请访问该既有条目。 |
| 进程内存 | 解析中的事件元数据、统计快照、解密后的 Gemini Cookie 请求头与 Chrome Safe Storage 密钥、DeepSeek API Key、T3 归属计算中的临时邮箱字符串及其 SHA-256、额度查询响应、公开价格表与参考汇率解析结果。 | 不主动写入日志、通知或小组件快照。Cookie、密钥、原始邮箱与 OAuth Token 随请求或作用域结束释放，不进入持久化层。 |
| 桌面小组件快照（默认位于 `~/Library/Application Support/AIUsage/Widget/snapshot.json`，扩展只有该文件的只读例外权限。配置 App Group 后改用共享容器） | 脱敏额度快照 `snapshot.json`，包含额度标题、账号显示标签、窗口剩余比例、重置时间、观测时间、今日请求数、今日输入量与提醒阈值。除 DeepSeek 外，`detail` 会清空。 | Cookie、API Key、Token、邮箱、提示词、回复或完整请求记录。 |
| Web 面板 `.cache/` | 可重建的派生额度快照与账号切换时间线，例如 `gemini-web-quota.json`、`antigravity-quota.json`、`antigravity-account-timeline.json`。目录权限 `0700`，文件权限 `0600`。 | Cookie、OpenCodex 管理令牌、原始邮箱、OAuth Token、请求正文。删除 `.cache/` 后重启或刷新即可重建。 |
| Web 面板本地配置 `monitor.config.json`（Git 忽略） | 你手动维护的账号别名、`emailHash`（邮箱小写 SHA-256）、本地数据源路径与可选的 Gemini 手动 Cookie 配置。原生应用自动发现此文件时只读取 profile 名、Cookie 模式、账号 id、别名与 `emailHash` 等白名单字段。 | 默认不写任何系统钥匙串。若你把手动 Cookie 放在这个文件或环境变量中，它会以明文留在你选择的本地位置，请不要共享或上传该文件。原生应用的手动 Cookie 存钥匙串，不写此文件，自动发现时也不读取 `geminiWebCookieHeader`。 |

### 明确不保存的数据

以下内容不会写入本应用的数据库、偏好设置、缓存、日志、通知或桌面小组件：

- 对话提示词、模型回复、代码正文、工具调用与工具返回内容、原始请求体、原始会话日志
- 明文 Cookie、`Cookie` 请求头、Chrome Safe Storage 密码或派生密钥
- 原始邮箱地址与账号登录标识，只使用小写十六进制 SHA-256 做本地匹配
- OAuth Access Token、Refresh Token、ID Token、OpenCodex 管理令牌（Web 面板仅在内存中读取本地令牌文件以访问本机 OpenCodex）、DeepSeek API Key（只存本应用钥匙串）
- 用户密码、设备指纹、遥测事件、使用统计、崩溃报告

原生事件模型 `Event` 只包含事件 ID、时间、供应商、模型、会话标识、Token 计数、账号、耗时、首字耗时、状态、来源、费用与币种。源码中不存在保存提示词或回复正文的字段。

手动会话归属与自定义模型价格写入 `UserDefaults`。显示币种、手动汇率、自动同步开关、历史保留期限、各来源轮询间隔与弹窗 AGY 账号展示方式同样写入本机偏好。T3 推断标签只在读取事件时于内存中叠加，不写入 SQLite。

## 三、出站网络目标

应用不会向你未启用的额度来源发请求，也不会向任何项目方或第三方分析服务发请求。公开模型价格表与参考汇率的自动同步默认开启，可在设置中随时关闭；它们只发送固定的匿名 HTTPS 只读请求，不包含任何用户数据。

| 触发条件 | 目标 | 发送内容 |
| --- | --- | --- |
| 启用 Claude Code 额度读取 | 无（纯本地文件只读） | 仅在本地只读解析 `~/.claude.json` 及可选 `~/.cc-switch/claude-accounts/*/config/.claude.json` 的 `cachedUsageUtilization` 与非敏感套餐档位；零出站网络请求，不读取 Anthropic 钥匙串/OAuth 凭据。 |
| 启用 Codex 额度查询 | 本机 `codex app-server` 子进程（由其使用你现有官方登录查询） | 通过标准输入输出发送初始化、账号读取与额度读取 JSON-RPC 请求。应用不读取或保存登录令牌。 |
| 启用 AGY 额度查询 | 本机 `agy usage --json` | 由 `agy` 使用当前官方登录查询额度。应用只读取标准输出中的额度 JSON。 |
| 启用 DeepSeek 余额且已配置 Key | `https://api.deepseek.com/user/balance` | `Authorization: Bearer <你的 Key>`。使用临时 `URLSession`，禁用 Cookie 存储、缓存与重定向。 |
| 启用 Gemini 网页额度 | `https://gemini.google.com` 的 `/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery` | 只发送该账号槽位查询所需的 `Cookie` 请求头与查询参数。支持 Chrome 自动、手动 Cookie 与 WebKit 备选三种模式。 |
| 启用 WebKit 备选并打开登录窗口 | `https://accounts.google.com`、`https://gemini.google.com`、`https://myaccount.google.com` | 独立 WebKit 会话的登录与页面加载内容。主窗口导航限制在这三个 Google 域名，其他主机被取消。 |
| 启用公开模型价格同步（自动同步默认开启，可在设置关闭） | `https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json`（LiteLLM 开源模型价格表） | 匿名只读 HTTPS GET，仅下载公开模型单价表，用于更新本地模型估算单价缓存。不发送用户数据、Cookie、账号、API Key 或统计记录。 |
| 启用公开参考汇率同步（自动同步默认开启，可在设置关闭） | `https://api.frankfurter.app`（ECB 参考汇率主源，当前将请求 301 重定向到同服务的 `https://api.frankfurter.dev`）；`https://open.er-api.com`（备选） | 匿名只读 HTTPS GET，仅提取公开 USD/CNY 参考汇率用于界面人民币折算展示。不发送用户数据、Cookie、账号、API Key 或统计记录。关闭自动同步后不再自动请求；同步失败时优先沿用已有缓存，无可用缓存时回退手动汇率（默认 7.20）。 |
| 打开本地 Web 面板 | 默认 `127.0.0.1:8610`，或你显式配置的局域网地址 | 浏览器与本机服务之间的页面与 API 请求。默认只绑定回环。开放局域网时同网段设备可只读查看且无登录认证。Web 服务访问你本机配置的 OpenCodex 管理接口（默认回环地址），管理令牌只在内存中使用，不返回浏览器。 |
| 本工具自建云端服务 | 无 | 本项目不存在此类服务、遥测端点或远程配置。 |

### 公开参考数据与品牌图标

- **公开模型价格与参考汇率。** 这两项都是可选公开参考数据，不涉及任何账号登录或用户数据。请求使用独立临时 `URLSession`，禁用 Cookie 存储、凭据存储与共享 URL 缓存，仅允许 HTTPS，并限制超时、响应大小与重定向目标（公开汇率主源只允许重定向到 Frankfurter 的 `api.frankfurter.dev`）。下载成功后只把公开模型单价、参考汇率、来源名称与更新时间写入本应用自己的本地缓存；模型估算单价按“自定义价格 > 同步的公开价格 > 离线内置价格”生效，模型名大小写不敏感去重。公开参考汇率只用于界面展示折算。可在设置中关闭自动同步；关闭后不向上述公开源发请求，回退离线内置价格表与手动汇率（默认 7.20）。同步失败时继续使用已有缓存或回退内置价格与手动汇率，不阻塞本地统计，也不影响官方额度查询。
- **品牌图标。** 应用内用于 Codex、Antigravity、Gemini、DeepSeek 的 4 枚供应商品牌图标取自开源包 `@lobehub/icons-static-svg`（MIT License），已静态编入应用代码。运行时不加载远程图标，也不向 lobehub、GitHub、CDN 或任何图标服务发起请求，运行时零外联。

## 四、Gemini 网页 Chrome Cookie 自动读取专项说明

### 为什么需要读取 Chrome Cookies 与钥匙串

Gemini 网页版没有面向本工具的独立额度 API。要读取某个 Google 账号在 `gemini.google.com` 的 5 小时与每周额度，必须携带该账号在浏览器里的登录 Cookie。

Chrome 在 macOS 上把 Cookie 元数据与加密值保存在 `~/Library/Application Support/Google/Chrome/<Profile>/Cookies` SQLite 数据库。加密 Cookie 的密钥由登录钥匙串中的 `Chrome Safe Storage` 条目（账户名 `Chrome`）派生。Chrome 在本机使用其标准格式加密，常见为 `v10` 前缀、PBKDF2-HMAC-SHA1（`saltysalt`，1003 次迭代，16 字节密钥）与 AES-128-CBC。

因此，Chrome 自动模式需要两件事：

1. 以只读方式直接打开所选 Chrome profile 的 `Cookies` SQLite 数据库（不在磁盘生成临时副本），SQL 先按精确域名（`gemini.google.com`、`.gemini.google.com`、`google.com`、`.google.com`）取出候选行，再由内存逻辑按请求路径与过期时间过滤，只解密查询 `gemini.google.com` 所需的 Cookie 行。
2. 通过 macOS 安全框架只读获取既有 `Chrome Safe Storage` 条目，按 Chrome 标准格式在内存中派生密钥，并只解密上述必需 Cookie 的值。

### 数据流与安全保证

1. 只有在你启用 Gemini 网页、选择 Chrome 自动模式、配置了账号槽位并触发刷新时，应用才读取 Chrome Cookie。自动刷新默认 30 分钟一次，手动刷新立即执行。
2. 应用直接以严格只读模式（`SQLITE_OPEN_READONLY`）打开 Chrome `Cookies` 数据库，**不在磁盘生成任何临时副本**，不写数据库，不修改 schema，不写入、刷新或删除 Chrome Cookie，也不修改 `Chrome Safe Storage` 或 Chrome 登录态。
3. Cookie 明文、`Cookie` 请求头与 Chrome Safe Storage 密码或派生密钥只存在于进程内存中，仅用于向官方 `https://gemini.google.com` 发起 HTTPS 额度查询。请求禁用重定向，并校验目标域名。
4. 为避免同一轮多账号（如主号 `/u/0` 与小号 `/u/1`）并行刷新时重复弹出系统钥匙串提示，派生密钥仅在进程内存中短暂缓存（最多 60 秒 TTL），且在切换模式、更改 Chrome Profile、停用全部 Gemini 槽位或点击「清理本地额度缓存」时立即清除。查询返回后只解析 5 小时与每周剩余比例、重置时间与套餐档位，保存为脱敏额度快照。

应用保证 Cookie 与 Chrome Safe Storage 信息不落盘、不写数据库、不写 `UserDefaults`、不写 `.cache/`、不进日志、不进通知、不进错误详情、不写小组件快照、不进入应用导出的备份，也不返回给浏览器或其他应用。应用不导出 Chrome 密钥，不把 Cookie 用于 `gemini.google.com` 之外的任何目标。

### 手动 Cookie 与 WebKit 备选

- **原生应用手动 Cookie**。你在设置中粘贴的 `Cookie` 请求头只保存到本应用专属钥匙串项 `local.aiusage.gemini` / `manual`，不写入 `UserDefaults`、SQLite、日志或小组件。保存后输入框清空，界面只显示“已配置”状态。点击“清除手动 Cookie”会删除该钥匙串项。它只用于向 `gemini.google.com` 查询额度。
- **Web 面板手动 Cookie**。Web 面板通过 Git 忽略的本地 `monitor.config.json` 中的 `geminiWebCookieHeader` 或环境变量 `GEMINI_WEB_COOKIE_HEADER` 读取手动 Cookie。它不会写入 `.cache/`，也不会返回给浏览器，但会以明文保存在你选择的本地配置或环境变量中。使用后请限制文件权限并避免共享。
- **WebKit 备选**。使用应用自己的独立 WebKit 会话，由你在应用内打开 Google 登录页并核对账号。该模式不读取 Chrome Cookies 数据库、不读取 `Chrome Safe Storage` 钥匙串项，也不复用 Chrome 登录态。应用可在设置中清除自己的 WebKit 会话数据，清除操作不影响 Chrome。

### 拒绝授权、失败与降级行为

- 如果你拒绝钥匙串授权、取消系统提示，或 `Chrome Safe Storage` 条目不存在、为空、无法读取，应用只将 Gemini 网页来源标记为失败并给出可理解的本地错误。
- 如果 Chrome 未安装、所选 profile 不存在、未登录 Gemini、Cookie 过期、Cookies 数据库被锁定、加密格式不受支持，或 Google 查询签名变化，应用同样只让 Gemini 网页来源失败。
- 失败时保留上一次成功的脱敏快照或显示占位，不把未知状态显示成 0%，不编造额度，不影响 Codex、DeepSeek、Antigravity 等其他来源。
- 授权失效或权限被拒绝后，应用进入退避或暂停状态，不循环弹窗，不自动申请完全磁盘访问权限或管理员权限，不改为浏览器自动化，不改为代理拦截。你可以在系统设置中重新授权，或改用手动 Cookie、WebKit 备选，或停用 Gemini 网页来源。
- 未配置任何 Gemini 网页账号槽位时，应用不向 `gemini.google.com` 发起额度查询。

## 五、T3 账号归属隐私说明

T3 Code 的多个 Antigravity profile 可能共享系统钥匙串，静态目录名不能可靠代表实际登录账号。为解决会话归属，应用提供可选的本地推断能力。只有本机配置提供了 `emailHash` 时才会进行匹配，你可以随时在设置中关闭账号推断或清除配置绑定。

### T3 实时额度

macOS「数据来源」与 Web 的 `t3AgyLive` 配置相互独立，默认关闭。开启后，每次刷新会扫描 T3 的 Antigravity 登录目录，按本机配置的邮箱摘要匹配账号。只有身份唯一时才为该账号创建临时目录（0700），复制完整登录文件（0600），并使用隔离的 HOME 运行官方 `agy usage --json`。这会向官方服务发起请求，可能触发 OAuth 续期。不会将副本写回 T3。请仅启用获准使用的账号和可信 CLI。

校验临时 CLI 日志中的登录身份，并检查原始文件在查询期间是否变化；无法确认时丢弃结果。临时目录中可能存在登录凭据、邮箱和 CLI 日志。成功或失败时清理目录，进程异常中断或断电可能留下 `aiusage-agy-*` 临时目录。不会将凭据和日志传给浏览器或小组件。关闭开关后停止使用这些凭据查询，不删除既有额度统计。

### 远程机器只读同步（SSH）

macOS「数据来源」支持可选配置多台远程机器（如 WSL、Linux 开发机或另一台 Mac），默认不配置、零后台连接。开启后通过系统 SSH 与 `rsync` 单向只读拉取：

- 默认使用系统本机免密 SSH（`BatchMode=yes`）；也支持在编辑弹窗中显式选择「SSH 密码认证」，密码仅存入本机 macOS 钥匙串（Keychain），调用时通过临时 `0700` 目录下的 `SSH_ASKPASS` 传递（不出现在命令行参数或日志中）并在结束后立即删除。两种模式均遵循 `~/.ssh/known_hosts` 主机指纹校验，不静默关闭指纹验证。
- 仅白名单拉取 `~/.codex/sessions`、`~/.codex/archived_sessions`、`~/.claude/projects` 下的 `.jsonl`，`~/.gemini/antigravity*/conversations` 与 `~/.t3/userdata/providers/antigravity/*/antigravity-acp/conversations` 下的 `.db`（含同级 `-wal`/`-shm`），以及 `antigravity-acp/log/*.log`。
- 显式排除所有其他文件与符号链接，绝不拉取远端 `auth.json`、`~/.claude.json`、`~/.claude/settings.json`、`antigravity-oauth-token`、`jetski-standalone-oauth-token`、Cookie 或 SSH 私钥。
- 镜像目录保存在本机应用数据目录的 `remotes/` 下（`0700` 权限）；不使用 `--delete`，远端离线或清理旧日志时保留本地已统计数据。移除远程机器时同时清理对应镜像目录与钥匙串中的远程 SSH 密码，不影响本地统计库。

### 会话归属读取哪些本地信息

- 只读扫描 T3 Antigravity ACP 日志中的认证行，例如 `applyAuthResult: email=...`，以及对应的会话 UUID。
- 只读读取 T3 profile 令牌或共享令牌文件中的 `id_token_email` 字段，用于识别 profile 当前的登录身份。
- 仅做会话归属时只提取邮箱字段，不使用令牌发起请求。

### 如何处理与保存

- 邮箱只在内存中去除多余空白并转为小写，立即计算 SHA-256 十六进制摘要。
- 摘要只与本机 `monitor.config.json` 中配置的 `emailHash` 比对。只有匹配唯一账号且会话证据无冲突时，才给出带“（推断）”标记的账号标签。
- 原始邮箱不写入 SQLite、`UserDefaults`、`.cache/`、日志、通知、小组件、API 响应或界面。Web 服务端也不向浏览器返回邮箱、账号归属凭据或令牌。
- 日志缺失、身份缺失或多重身份冲突的会话保持“未知”，不会自动归给某个账号。关闭账号推断只清除内存中的推断结果，不影响其他来源。
- 你通过界面手动为会话指定账号或为 Manager 快照命名时，应用会拒绝包含 `@` 邮箱、控制字符或明显凭据前缀的输入并限制长度，仅把 `provider|session` 与展示别名的映射写入本机 `UserDefaults`。手动归属优先于推断标签。

## 六、核验、备份与彻底清理

### 1. 核验网络出站目标

```sh
# 检查没有第三方依赖
cd macos && swift package show-dependencies
cat ../package.json

# 搜索源码中的外联地址（应只出现官方额度域名、可选公开价格与汇率域名及说明文字）
grep -rnE 'https?://' Sources ../src ../server.mjs
```

应用运行期间，短连接只在刷新、额度查询或公开参考数据同步时出现，建议在点击刷新与手动同步前后同时核对：

```sh
PID=$(pgrep -x AIUsage | head -1)
lsof -nP -a -p "$PID" -iTCP
nettop -n -m tcp -p "$PID"
# 也可以让 nettop 记录 5 个采样后退出
nettop -n -m tcp -p "$PID" -L 5 -s 1

# 检查应用签名权限，确认没有额外授权
codesign -d --entitlements :- macos/dist/AIUsage.app
```

也可使用 Little Snitch、LuLu 或系统防火墙的图形界面长期观察。正常运行时只应看到你启用的官方额度域名、本机回环连接，以及开启自动同步时出现的公开参考数据域名（`raw.githubusercontent.com`、Frankfurter 的 `api.frankfurter.app` / `api.frankfurter.dev`、备选 `open.er-api.com`）。关闭公开价格与汇率自动同步后，不应出现上述公开参考源连接。应用运行期间不应出现 lobehub、图标 CDN 或其他未列出的第三方主机连接。

### 2. 核验本地落盘边界

```sh
# 查看 SQLite 表结构与键名，确认没有提示词、回复、Cookie 或邮箱字段
sqlite3 "$HOME/Library/Application Support/AIUsage/usage.sqlite" '.schema'
sqlite3 "$HOME/Library/Application Support/AIUsage/usage.sqlite" \
  'SELECT key, length(value) FROM records ORDER BY key;'

# 查看偏好设置中保存的键与值（仅含设置与别名，不应出现 Cookie 或 API Key 明文）
defaults read local.aiusage.desktop

# 查看本应用保存的钥匙串条目标识（不打印密钥内容）
security dump-keychain | grep -i -A2 -B1 'local.aiusage'
```

`usage.sqlite` 中的 `events` 表只保存事件 JSON 与去重签名，`records` 表保存脱敏额度快照、扫描游标与公开价格/汇率缓存（`remote_pricing`，只含公开数据），`links` 表保存原生事件与可选导入事件的去重关联。

### 3. 导出与恢复本地备份

原生应用退出后，用它自己的应用数据目录做备份。先退出可以确保 SQLite WAL 已落盘：

```sh
# 先从菜单栏退出 AI Usage
ditto "$HOME/Library/Application Support/AIUsage" "$HOME/Desktop/AIUsage-backup"
defaults export local.aiusage.desktop "$HOME/Desktop/aiusage-preferences.plist"
```

- 备份包含用量事件元数据、账号别名、会话标识、额度快照与偏好设置。它不包含提示词、回复、代码正文、Cookie、API Key 或其他钥匙串内容。备份只包含导出时仍在本地数据库中的历史，超过当前保留期限且已被清理的历史无法由应用恢复。
- 备份仍属于私人数据，不要上传到网盘、聊天工具或公开仓库。
- 恢复时先退出应用，再把目录和偏好导回原位置：

```sh
ditto "$HOME/Desktop/AIUsage-backup" "$HOME/Library/Application Support/AIUsage"
defaults import local.aiusage.desktop "$HOME/Desktop/aiusage-preferences.plist"
```

- 恢复后如需要 DeepSeek 余额或手动 Gemini Cookie，请在设置中重新输入，它们不在备份中。
- Web 面板的 `.cache/` 是派生缓存，不需要备份。若你修改过 `monitor.config.json`，请自行安全保存该文件。文件中可能包含手动 Cookie 与 `emailHash`。

### 4. 历史保留与自动清理

- **默认保留上限为 180 天。** 本地数据库中的用量历史默认只保留最近 180 天，可在设置中调整为 90 天、180 天、365 天或永久保留。保留期限只作用于本应用自己的 `usage.sqlite`，不会修改或删除 Codex、Antigravity、CC Switch、OpenCodex、Chrome 等第三方原始文件。
- **自动清理与压缩。** 保留期限非永久时，应用会在启动时及运行期间定期自动删除早于保留期限的历史事件，并清理只与这些事件关联的去重链接；也可在设置中手动执行清理。发生删除后会执行 SQLite WAL checkpoint、`VACUUM` 与内存收缩以回收磁盘空间，界面会显示清理条数；若压缩步骤失败，已删除记录仍生效并会明确提示压缩失败。当前额度快照、扫描游标、手动会话归属、自定义价格、偏好设置与公开价格/汇率缓存不在历史事件裁剪范围内。
- **生效与恢复。** 调小保留期限后，在下一次自动或手动清理时生效。选择“永久保留”时不会自动删除历史。清理不可恢复；需要保留超过期限的记录时，请先导出备份或选择更长保留期限。`VACUUM` 在本地数据库文件上重建并回收空闲页，执行期间可能需要短暂的空闲磁盘空间，不会上传数据或触碰第三方文件。

### 5. 清理缓存

- **原生应用**。在设置中执行“清理本地缓存”会清空本应用保存的额度快照与速率历史、压缩数据库并更新桌面小组件快照。采集到的用量历史、手动会话归属、自定义价格与公开价格/汇率缓存不受影响，第三方软件数据也不会被触碰。
- **Web 面板**。停止服务后删除仓库根目录下的 `.cache/`，再重新启动或刷新即可重建。此操作不会修改 OpenCodex、CC Switch、Antigravity 或 Chrome 的数据。

### 6. 彻底卸载并清理所有本地文件与钥匙串项

以下操作不可恢复。如需保留统计，请先按上文“导出与恢复本地备份”导出备份。

1. 退出 AI Usage，确认没有残留进程。在“系统设置 → 通用 → 登录项与扩展”中关闭 AI Usage 的登录启动项，并移除桌面小组件与通知授权。

   ```sh
   pgrep -x AIUsage || echo "没有运行中的 AIUsage"
   ```

2. 删除应用本体。按你的安装位置执行，例如从“应用程序”删除，或清理仓库内的构建产物：

   ```sh
   rm -rf /Applications/AIUsage.app
   rm -rf macos/dist macos/.build
   ```

3. 删除应用数据、偏好与 WebKit 备选会话缓存。路径只属于本应用，若某项不存在会安全跳过：

   ```sh
   rm -rf "$HOME/Library/Application Support/AIUsage"
   defaults delete local.aiusage.desktop 2>/dev/null || true
   rm -rf "$HOME/Library/WebKit/local.aiusage.desktop"
   rm -rf "$HOME/Library/HTTPStorages/local.aiusage.desktop"
   rm -rf "$HOME/Library/Caches/local.aiusage.desktop"
   rm -rf "$HOME/Library/Saved Application State/local.aiusage.desktop.savedState"
   ```

   如果曾使用启用 App Group 的签名构建，再按你的共享组标识删除小组件快照与容器。例如：

   ```sh
   rm -f "$HOME/Library/Group Containers/<你的共享组>/snapshot.json"
   rm -rf "$HOME/Library/Containers/local.aiusage.desktop.widget"
   ```

4. 删除本应用写入的钥匙串项。先删除已知的 DeepSeek 与手动 Gemini Cookie 条目：

   ```sh
   security delete-generic-password -s local.aiusage.deepseek -a balance 2>/dev/null || true
   security delete-generic-password -s local.aiusage.gemini -a manual 2>/dev/null || true
   ```

   再打开“钥匙串访问”搜索 `local.aiusage`，删除本应用创建的全部条目。手动 Gemini Cookie 与 DeepSeek Key 都在这里。**不要删除 `Chrome Safe Storage`**，它属于 Chrome，本应用从未创建或修改它。

5. 清理 Web 面板（如果使用过）：

   ```sh
   # 先停止本仓库的 Web 服务进程
   rm -rf .cache
   rm -f monitor.config.json
   ```

   仅在你不再需要配置时删除 `monitor.config.json`。如果手动 Cookie 或任何令牌曾写入 shell 环境变量，请一并从 shell 配置中移除。

6. 核对清理结果：

   ```sh
   test ! -e "$HOME/Library/Application Support/AIUsage" && echo "应用数据已删除"
   defaults read local.aiusage.desktop >/dev/null 2>&1 || echo "偏好已删除"
   security find-generic-password -s local.aiusage.deepseek -a balance >/dev/null 2>&1 \
     || echo "DeepSeek 钥匙串项已删除"
   security find-generic-password -s local.aiusage.gemini -a manual >/dev/null 2>&1 \
     || echo "手动 Gemini Cookie 钥匙串项已删除"
   pgrep -x AIUsage || echo "没有残留进程"
   ```

## 七、相关文档

- [README](../README.md)：项目定位、Web 面板运行方式与 macOS 原生应用入口。
- [macOS 原生应用验收清单](MACOS_APP_ACCEPTANCE.md)：人工验收步骤，包括 Chrome Cookie、手动 Cookie、安全声明置顶、多供应商菜单栏、主窗口、公开价格与汇率同步、历史保留裁剪、全局币种切换与长期内存口径。
