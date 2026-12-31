#!/usr/bin/env node
import path from "node:path";
import { fileURLToPath } from "node:url";
import { resolveConfig } from "./src/config.mjs";
import { ClaudeUsageSource } from "./src/sources/claude-usage.mjs";
import { ClaudeQuotaSource } from "./src/sources/claude-quota.mjs";
import { DashboardService } from "./src/dashboard.mjs";
import { createHttpServer } from "./src/http.mjs";
import { OpenCodexSource } from "./src/sources/opencodex.mjs";
import { AntigravityAccounts } from "./src/sources/antigravity-accounts.mjs";
import { AntigravityManagerQuotaSource } from "./src/sources/antigravity-manager.mjs";
import { AntigravityQuotaSource } from "./src/sources/antigravity-quota.mjs";
import { AntigravityUsageSource } from "./src/sources/antigravity-usage.mjs";
import { GeminiWebQuotaSource } from "./src/sources/gemini-web-quota.mjs";

const baseDir = path.dirname(fileURLToPath(import.meta.url));
const config = resolveConfig({ baseDir });

const opencodex = new OpenCodexSource(config);
const antigravityManager = new AntigravityManagerQuotaSource(config);
const antigravityAccounts = new AntigravityAccounts(config, { manager: antigravityManager });
const antigravityUsage = new AntigravityUsageSource(config, { accounts: antigravityAccounts });
const antigravityQuota = new AntigravityQuotaSource(config, { accounts: antigravityAccounts });
const geminiWebQuota = new GeminiWebQuotaSource(config);
const dashboard = new DashboardService({
  config,
  opencodex,
  claudeUsage: new ClaudeUsageSource(config),
  claudeQuota: new ClaudeQuotaSource(config),
  antigravityUsage,
  antigravityQuota,
  antigravityAccounts,
  antigravityManager,
  geminiWebQuota,
});
const server = createHttpServer({ config, dashboard });

server.on("error", (error) => {
  if (error?.code === "EADDRINUSE") {
    console.error(`[错误] 端口 ${config.port} 已被占用`);
  } else {
    console.error(`[错误] 服务启动失败 ${error?.message || ""}`.trim());
  }
  process.exit(1);
});

server.listen(config.port, config.host, () => {
  console.log("");
  console.log("  AI 用量监控已启动");
  console.log(`  地址      http://${config.host}:${config.port}`);
  console.log(`  OpenCodex ${config.opencodexHome}`);
  console.log(`  CC Switch ${config.ccSwitchDb}`);
  console.log(`  Antigravity Manager ${config.antigravityManagerHome}`);
  if (geminiWebQuota.hasConfiguredAccounts) {
    console.log(`  Gemini 网页 ${config.geminiWebAccounts.length} 个账号（${config.geminiWebCookieSource === "manual" ? "手动 Cookie" : "Chrome Cookie"}）`);
  }
  console.log("  只读模式，仅监听本机");
  console.log("");

  opencodex.warm();
  antigravityQuota.startAutoRefresh();
  geminiWebQuota.startAutoRefresh();
});

let closing = false;
function shutdown(signal) {
  if (closing) return;
  closing = true;
  console.log(`\n收到 ${signal}，正在停止…`);
  antigravityQuota.stop();
  geminiWebQuota.stop();
  dashboard.close();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
