# Web 面板使用说明

从仓库根目录运行下列命令。

## 项目定位

- 状态：`active`
- 责任面：`R1` 个人可恢复，失败只影响本机或受信任局域网查看，不修改源数据
- 运行面：`S1` 单机常驻，一个 Node 进程监听 `8610`，默认只绑定回环，可显式开放局域网
- 数据面：`D0` 可重建，只有 `.cache/` 下的派生额度快照与账号切换时间线
- 协作面：`C0` 个人维护，单一维护者
- 真实消费者：本机维护者个人
- 交付形态：本机 Web 服务，无构建产物
- 关键故障：本机服务停止或上游额度源不可用，只影响查看，不修改源数据
- 当前不引入：CI、发布流水线、外部数据库、容器或任务队列
- 身份保留：现有 Git 提交身份与作者邮箱由维护者明确允许，保持不变；仓库使用相同 repo-local Git 身份
- 局域网边界：可向受信任局域网只读开放，无登录认证，不对外开放公网
- 复核触发：扩大网络暴露范围、出现外部用户、新增数据源、多人维护或开始对外部署时

## 能看什么

- 额度卡片
  - Codex 5 小时和每周窗口，剩余百分比、重置时间和套餐
  - DeepSeek API 余额
  - 反重力按账号拆分的 Gemini、Claude / GPT 的 5 小时和每周剩余比例
  - Gemini 网页（Gemini app / gemini.google.com/usage）在同一张卡片内左右并排按 Google 账号分组显示 5 小时和每周额度，独立于反重力和 Gemini CLI
- 用量总览
  - 请求数、有效计量数、总输入、模型输出、缓存命中率和估算费用
  - 按模型统计并区分供应商
- 最近请求
  - 时间、供应商、模型、输入、命中、未命中、输出、命中率、耗时和状态
  - 服务端筛选与分页，支持完整历史
- 多供应商筛选
  - 全部 / Codex / DeepSeek / 反重力
  - 选择反重力后可按账号筛选，例如全部账号 / 主号 / 小号
- 数据源状态
  - OpenCodex、CC Switch 反重力日志、agy 额度、Antigravity Manager 额度和 Gemini 网页额度的状态和更新时间
- 响应式布局
  - 桌面端左侧固定额度栏，滚动日志时额度保持可见
  - 平板端额度卡双列排列，手机端使用可左右滑动的额度卡和双列指标卡
- 强制刷新
  - 右上角刷新按钮会通过 OpenCodex 主动刷新 Codex 与 DeepSeek 额度，并立即查询一次反重力额度和已配置的 Gemini 网页额度
  - 各家额度并行刷新，统计与日志缓存同时清空重读
  - 刷新中显示转圈状态，成功或失败会弹出提示

## 运行与恢复

要求 Node.js 24 或更高版本，当前已在 Node.js 24.14.1 验证。项目使用 Node 内置的 SQLite 读取 CC Switch 数据库，没有 npm 依赖。

### 启动

```bash
npm start
```

打开 <http://127.0.0.1:8610>。

也可以直接运行：

```bash
node --no-warnings server.mjs
```

数据源要求：

- OpenCodex 正在运行，并提供本地管理接口和 `admin-api-token`
- CC Switch 正在运行并同步反重力会话用量
- 已安装 `agy` 并完成官方登录，用于查询反重力额度

### 局域网访问

默认只监听 `127.0.0.1`。需要让同一局域网内的其他设备访问时，使用仓库根目录下被 Git 忽略的 `monitor.config.json` 或环境变量：

```bash
HOST=0.0.0.0 npm start
```

然后访问 `http://<本机局域网IP>:8610/`。macOS 可用下面的命令查看当前 IP：

```bash
ipconfig getifaddr en0
```

在 `HOST=0.0.0.0` 模式下，Host 校验会自动允许本机网卡的 IP 地址。如果要用自定义主机名访问，在 `allowedHosts` 或 `ALLOWED_HOSTS` 中加入该主机名，例如 `ALLOWED_HOSTS=my-mac.local`。未知 Host 仍会被拒绝。

局域网模式没有登录认证，只应在受信任的家庭或内网使用，不要把 8610 端口映射到公网。

### 健康检查

```bash
curl -fsS http://127.0.0.1:8610/api/health
```

返回 `status: "ok"` 且各数据源状态可见，即表示本机服务正在运行。

### 停止与重启

- 前台运行使用 `Ctrl-C` 停止，之后重新执行 `npm start`
- 当前机器的后台包装脚本在仓库外的 `../start.sh` 与 `../stop.sh`。`start.sh` 同时管理 OpenCodex 和监控，`stop.sh` 会关闭两者；全新克隆不包含这两个脚本，只提供 `npm start`
- 当前没有 launchd 或系统服务，机器重启后需要手动启动；这是有意保持的最小运行边界

### 恢复

- `.cache/` 只保存派生额度快照，删除后重启或点击刷新即可重建
- 本工具不写 OpenCodex、CC Switch 或反重力数据，不需要备份它们的副本
- 如果某个数据源不可用，确认对应的 OpenCodex、CC Switch 或 `agy` 登录状态后点击刷新；失败时页面保留上一次快照
- 如果 8610 被占用，先停止占用该端口的本监控进程，再重新启动

### 回滚

Web 面板无需构建和数据库迁移。工作区干净时，回滚只需切到上一可用提交并重启：

```bash
git log --oneline
git switch --detach <上一可用提交>
npm start
```

确认 `/api/health` 正常即可；需要继续开发时切回 `git switch main`。对外部署回滚不属于当前范围。

## 数据来源

| 数据 | 来源 | 说明 |
| --- | --- | --- |
| Codex 额度 | OpenCodex `GET /api/quota-pool` | 读取 Codex 官方额度快照，手动刷新时通过 `/api/provider-quotas?refresh=1` 触发主动探测 |
| DeepSeek 余额 | OpenCodex `GET /api/quota-pool` | OpenCodex 通过官方 `/user/balance` 获取余额，手动刷新时触发主动探测 |
| 反重力额度 | `agy usage --json` + Antigravity Manager 账号快照 + CC Switch 缓存 | 每个账号选取观测时间最新的有效来源：当前 `agy` 登录账号实时查询、Manager 定时快照、CC Switch 历史缓存 |
| Gemini 网页额度 | `gemini.google.com` 的 `getUsageInfo` 查询 + Chrome 登录 Cookie（或手动 Cookie） | 与 CodexBar 的 Gemini app 来源相同；按 `/u/N` 账号槽位分别请求，读取 5 小时和每周已用比例、重置时间与 Pro 档位 |
| Codex / DeepSeek 用量与费用 | OpenCodex `GET /api/usage` | 支持自定义时间窗口，返回模型、供应商和估算费用 |
| Codex / DeepSeek 完整请求日志 | OpenCodex `usage.jsonl` 增量读取 | 启动后只读增量新增内容，不限制 10,000 条 |
| 反重力请求日志 | CC Switch SQLite 的 `proxy_request_logs` | 只读筛选 `app_type = 'agy'`，再按 `session_id` 映射到主号或小号 |

服务端不会向浏览器返回 OpenCodex 管理令牌、反重力凭据、Gemini Cookie、邮箱或原始配置文件。

## Token 口径

页面统一使用以下口径：

```text
总输入 = 未缓存输入 + 缓存读取 + 缓存写入
命中   = 缓存读取
未命中 = 未缓存输入 + 缓存写入
命中率 = 命中 / 总输入
```

Codex / DeepSeek 直接使用 OpenCodex 的 `inputTokens` 和缓存命中字段。

反重力在 CC Switch 里的 `input_tokens` 是未缓存输入，与 `cache_read_tokens` 分开。接入时已经转换成上面的统一口径。

## 配置

可复制 `monitor.config.example.json` 为 `monitor.config.json`（已在 `.gitignore` 中忽略），或使用环境变量覆盖。

### 反重力多账号配置

Web 端在本地配置顶层设置 `"t3AgyLive": true` 并重启服务后启用。macOS 端独立使用「数据来源」开关，需要开启配置自动发现或选定配置文件。两端默认关闭，建议只在常用的一端启用，避免重复查询。请使用可信的官方 `agy`，不要从他人提供的配置中加载可执行程序。

实时查询要求每个账号有唯一的 `emailHash`，按登录身份匹配目录，不依赖 `t3ProviderId`。两端都不会自动修改账号映射。仅支持已落盘的 `antigravity-acp/antigravity-oauth-token` 登录文件。没有匹配时使用独立 CLI。存在匹配时，仅向匹配账号发起查询；失败时可显示已有 AM 或 CC Switch 快照，其他账号不借用该结果。详见[隐私说明](PRIVACY_AND_SECURITY.md#t3-实时额度)。

多账号通过本地忽略的 `monitor.config.json` 配置，示例：

```json
{
  "antigravityAccounts": [
    {
      "id": "main",
      "label": "主号",
      "t3ProviderId": "antigravity",
      "ccSwitchAccountId": "主号在 CC Switch 里的账号 ID",
      "managerAccountId": "主号在 Antigravity Manager 里的账号 ID",
      "emailHash": "主号邮箱小写后的 SHA-256（可选）"
    },
    {
      "id": "alt",
      "label": "小号",
      "t3ProviderId": "antigravity_antigravity2",
      "ccSwitchAccountId": "小号在 CC Switch 里的账号 ID",
      "managerAccountId": "小号在 Antigravity Manager 里的账号 ID",
      "emailHash": "小号邮箱小写后的 SHA-256（可选）"
    }
  ],
  "activeAntigravityAccount": null
}
```

- `t3ProviderId` 对应 T3 Code 的 `~/.t3/userdata/providers/antigravity/<sha256(providerId)>/antigravity-acp/conversations`。T3 的多个 Antigravity profile 可能共享系统 Keychain，实际账号可能随全局登录切换，因此它只作为没有登录日志和令牌身份时的静态回退
- `emailHash` 可选，填账号邮箱小写后的 SHA-256（`printf %s 'user@example.com' | tr '[:upper:]' '[:lower:]' | shasum -a 256`）。它用于把 T3 ACP 日志的认证行、T3 profile 令牌和 `~/.gemini/jetski-standalone-oauth-token` 里的 `id_token_email` 匹配到账号；不填时回退到原来的 `t3ProviderId` 目录归属
- `ccSwitchAccountId` 对应 `~/.cc-switch/agy_accounts.json` 的账号 key，用于匹配该账号最近一次额度缓存
- `managerAccountId` 对应 `~/.antigravity_tools/accounts/<id>.json` 的文件名，用于只读读取 Antigravity Manager 的额度快照和当前账号
- `activeAntigravityAccount` 留空时，优先用当前 `agy usage --json` 的额度窗口与 Manager 各账号快照匹配当前账号；匹配不明确时再以 CC Switch 最近一次额度查询时间判断 `agy` 登录账号
- Antigravity Manager 需要开启 `quota_polling` 并把 `active_only` 设为 `false`，双号快照才会按轮询间隔更新
- 原生 Antigravity 和 `agy` CLI 的会话目录是共享的，按账号切换时间边界归属；T3 Code 会话优先按 ACP 日志里的实际登录身份归属（同一会话以最新认证日志为准），日志缺失时依次回退到 profile 令牌、全局令牌和 `t3ProviderId` 静态映射

### Gemini 网页额度配置

Gemini 网页额度是独立的 Google 账号额度，和反重力里的 Gemini Models 不是同一份额度。配置后在额度栏的同一张卡片内左右并排、按账号分组显示 5 小时和每周剩余比例，示例：

```json
{
  "geminiWebAccounts": [
    { "id": "main", "label": "主号", "accountIndex": 0 },
    { "id": "alt", "label": "小号", "accountIndex": 1 }
  ],
  "geminiWebCookieSource": "chrome",
  "geminiWebChromeProfile": "Default",
  "geminiWebRefreshMs": 1800000
}
```

- `accountIndex` 对应 Gemini 网页 URL 里的 `/u/N`。同一个 Chrome 登录会话里的多个 Google 账号依次是 `0`、`1`……；`id` 用于缓存和接口标识，`label` 是页面显示名称
- 默认 `geminiWebCookieSource` 为 `chrome`：只读打开 `~/Library/Application Support/Google/Chrome/<geminiWebChromeProfile>/Cookies`，用 macOS 钥匙串里的 `Chrome Safe Storage` 解密 `gemini.google.com` 所需 Cookie。首次读取可能弹出一次钥匙串授权，需要点允许
- 也可以把 `geminiWebCookieSource` 设为 `manual`，并把 `geminiWebCookieHeader`（或环境变量 `GEMINI_WEB_COOKIE_HEADER`）设为从浏览器复制的 `Cookie` 请求头。这种方式不访问钥匙串，但 Cookie 过期后需要手动更新
- 不配置 `geminiWebAccounts` 时不请求 Gemini 网页，也不显示对应卡片和数据源状态
- 自动刷新默认每 30 分钟一次（`geminiWebRefreshMs`，不再沿用 `QUOTA_REFRESH_MS`）；右上角刷新按钮始终立即触发查询，不受该间隔限制
- 查询签名来自 Gemini 网页公开的 UsagePageSurface 脚本，与 CodexBar 的 Gemini app 来源一致；Google 调整接口或登录状态失效时，卡片会保留上次快照并显示错误原因

| 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `HOST` | `127.0.0.1` | 监听地址 |
| `PORT` | `8610` | 监听端口 |
| `ALLOWED_HOSTS` | 空 | 额外允许的 Host 主机名，逗号分隔，不带协议和端口 |
| `OPENCODEX_HOME` | `~/.opencodex` | OpenCodex 数据目录 |
| `OPENCODEX_URL` | 自动探测 | OpenCodex 管理接口地址 |
| `OPENCODEX_API_TIMEOUT_MS` | `8000` | OpenCodex 本地接口超时 |
| `CC_SWITCH_DB` | `~/.cc-switch/cc-switch.db` | CC Switch SQLite 数据库 |
| `AGY_ACCOUNTS_FILE` | `~/.cc-switch/agy_accounts.json` | CC Switch 反重力账号缓存，只读取白名单字段 |
| `ANTIGRAVITY_MANAGER_HOME` | `~/.antigravity_tools` | Antigravity Manager 数据目录 |
| `T3_USERDATA_DIR` | `~/.t3/userdata` | T3 Code 数据目录，用于映射反重力账号会话 |
| `ACTIVE_ANTIGRAVITY_ACCOUNT` | 自动判断 | 覆盖当前 `agy` 登录账号 ID |
| `AGY_BIN` | `~/.local/bin/agy` 或 PATH 中的 `agy` | 反重力 CLI |
| `AGY_TIMEOUT_MS` | `25000` | `agy usage --json` 超时 |
| `QUOTA_REFRESH_MS` | `300000` | 反重力额度刷新间隔 |
| `MANAGER_QUOTA_STALE_MS` | `5400000` | Antigravity Manager 快照过期阈值 |
| `GEMINI_WEB_COOKIE_SOURCE` | `chrome` | Gemini 网页额度 Cookie 来源：`chrome` 或 `manual` |
| `GEMINI_WEB_COOKIE_HEADER` | 空 | 手动 `Cookie` 请求头，仅在 `manual` 模式使用 |
| `GEMINI_WEB_CHROME_PROFILE` | `Default` | Chrome profile 目录名 |
| `GEMINI_WEB_CHROME_COOKIES_DB` | 自动定位 | 覆盖 Chrome Cookies SQLite 文件路径 |
| `GEMINI_WEB_REFRESH_MS` | `1800000`（30 分钟） | Gemini 网页额度自动刷新间隔；手动刷新按钮仍立即触发 |
| `GEMINI_WEB_TIMEOUT_MS` | `15000` | Gemini 网页查询超时 |

## 接口

| 接口 | 说明 |
| --- | --- |
| `GET /api/dashboard?range=1h&provider=all` | 总览、模型汇总、额度和数据源状态；配置了 Gemini 网页账号时 `quotas.geminiWeb` 返回逐账号额度；`provider=antigravity` 时可加 `account=main` 或 `account=alt` |
| `GET /api/requests?range=1h&provider=all&page=1&pageSize=50` | 分页请求日志；反重力同样支持 `account` 过滤 |
| `GET /api/health` | 本地数据源健康状态 |
| `POST /api/refresh` | 并行触发 OpenCodex 额度主动探测、`agy usage --json` 与 Gemini 网页查询，清空本地缓存，仅接受同源请求 |

`range` 支持 `1h`、`5h`、`1d`、`7d`、`all`。

`provider` 支持 `all`、`codex`、`deepseek`、`antigravity`。

## 安全与只读边界

更完整的数据边界、Cookie 处理、核验命令与卸载清理步骤见 [本地数据隐私与安全声明](PRIVACY_AND_SECURITY.md)。

- 默认只监听本机回环地址；只有将 `HOST` 或配置中的 `host` 设为 `0.0.0.0` 才开放局域网。
- 校验 `Host`，只接受回环地址、当前监听端口、本机网卡 IP 和 `ALLOWED_HOSTS` 白名单，防止 DNS rebinding。
- 不发送跨域响应头。
- `POST /api/refresh` 校验同源 `Origin` 与 `Sec-Fetch-Site`。
- 不提供旧版 `/api/state` 和 `/api/servicelog`，避免泄露 `runtime-port.json` 与原始服务日志。
- 所有外部数据源只读。
- 除可选的 T3 临时查询目录外，持久化写入项目自己的 `.cache/`，只保存清洗后的额度快照（反重力、Gemini 网页）和账号切换时间线。
- 服务端只白名单读取 `~/.cc-switch/agy_accounts.json` 的账号时间戳、最近额度和额度查询时间，不读取或返回邮箱、凭据和令牌。
- 服务端只白名单读取 Antigravity Manager 账号文件里的额度窗口和观测时间，不读取或返回邮箱、令牌、设备指纹或其他账号元数据。
- 为把 T3 Code 会话归属到账号，服务端只读扫描 T3 ACP 日志中的认证行，并读取 T3 profile 令牌文件与 `~/.gemini/jetski-standalone-oauth-token` 里的 `id_token_email` 字段；邮箱只在内存中计算 SHA-256 并与本地 `emailHash` 比对，不返回、不写入缓存或日志
- Gemini 网页 Cookie 只在内存中用于请求 `gemini.google.com`，不落盘、不返回浏览器、不写入日志；Cache 文件里只有额度窗口、档位和观测时间。手动 Cookie 模式由用户写入本地忽略的 `monitor.config.json` 或环境变量
- 不修改 OpenCodex、反重力、CC Switch 或 Chrome 的配置，也不接管任何登录。
- 局域网模式没有登录认证，同网段设备可以只读查看页面数据；不要暴露到公网。

## 测试

```bash
npm test
```

测试覆盖：

- token 与缓存口径转换
- 三家额度字段解析（含 Antigravity Manager 快照）
- Antigravity Manager 白名单读取、过期降级和按观测时间合并
- 增量 JSONL 读取与截断重置
- SQLite 只读查询与分页
- `agy` 成功、失败和缓存降级
- Host 校验、安全响应头、参数校验和静态路径越界
- Gemini 网页额度响应解析、双账号刷新、失败隔离和快照脱敏
- Chrome Cookie 解密、域 / 路径 / 过期过滤和钥匙串降级
- T3 会话按 ACP 登录日志、profile 令牌和共享令牌匹配账号，不泄露原始邮箱或令牌

## 已知限制

- 自动轮询每 10 秒重新读取 OpenCodex 用量、日志和额度池缓存，页面隐藏时暂停；Codex 与 DeepSeek 额度的主动探测由右上角刷新按钮触发。
- `agy usage --json` 可能耗时数秒或超时；超时时保留上一次成功快照。
- CC Switch 反重力日志约每几分钟同步一次，存在同步延迟。
- 反重力一个账号的用量要等 CC Switch 完成一次会话同步后才会进入页面。
- 反重力日志依赖 CC Switch 的表结构。结构变化时会显示数据源不可用，其他功能继续工作。
- `agy` 的官方命令一次只能查当前登录账号。配置 `managerAccountId` 后，其他账号优先显示 Antigravity Manager 最近一次轮询快照，页面刷新间隔取决于 Manager 的轮询设置。
- 原生 Antigravity 与 `agy` CLI 共用会话目录，历史会话按账号切换时间线归属；T3 Code 会话按账号 profile 精确归属。
- 费用为模型价格估算，不代表订阅账单或实际扣款。
- 刷新按钮通过 OpenCodex 的官方额度探测接口刷新 Codex 与 DeepSeek，反重力通过 `agy` 自己的登录查询。启用 T3 实时查询会向隔离的 agy 子进程提供临时登录副本。
- 部分额度刷新失败时，页面仍会刷新其他成功的数据源，并保留失败项的旧快照。
- 不读取 T3 Code 用量缓存，只读取其账号 profile 目录、ACP 日志的认证行和令牌里的 `id_token_email` 来归属 CC Switch 已同步的会话，避免重复计数。
- 开启局域网访问后，同一受信任网络内的设备无需登录即可查看用量和额度并获得刷新按钮。
- Gemini 网页额度依赖浏览器里的 Gemini 登录 Cookie 和 Google 非公开 GraphQL 查询签名。Cookie 过期、Google 要求浏览器验证或签名变化时会保留旧快照并提示错误；重新登录 Chrome 或更新签名后重试。
- Gemini 网页额度只显示额度卡片，不包含 Gemini 网页请求日志；请求日志仍只覆盖 Codex、DeepSeek 和反重力。
- Chrome Cookie 读取默认使用 `Default` profile，其他 profile 请设置 `GEMINI_WEB_CHROME_PROFILE`；独立 Gemini 应用的登录态不会被读取，需要同一账号在 Chrome 中登录 Gemini 网页或使用手动 Cookie

## 目录结构

```text
ai-usage-dashboard/
  server.mjs
  src/
    config.mjs
    http.mjs
    normalize.mjs
    cache.mjs
    dashboard.mjs
    sources/
      opencodex.mjs
      incremental-jsonl.mjs
      antigravity-accounts.mjs
      antigravity-manager.mjs
      antigravity-usage.mjs
      antigravity-quota.mjs
      gemini-web-cookies.mjs
      gemini-web-quota.mjs
  public/
    index.html
    app.js
    styles.css
  test/
    dashboard.test.mjs
    normalize.test.mjs
    sources.test.mjs
    security.test.mjs
    gemini-web.test.mjs
```
