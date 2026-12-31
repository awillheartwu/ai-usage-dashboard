import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

export const RANGE_DEFS = Object.freeze({
  "1h": { key: "1h", label: "1小时", spanMs: 60 * 60 * 1000 },
  "5h": { key: "5h", label: "5小时", spanMs: 5 * 60 * 60 * 1000 },
  "1d": { key: "1d", label: "1天", spanMs: 24 * 60 * 60 * 1000 },
  "7d": { key: "7d", label: "7天", spanMs: 7 * 24 * 60 * 60 * 1000 },
  all: { key: "all", label: "全部", spanMs: null },
});

export const PROVIDER_FILTERS = Object.freeze(["all", "codex", "claude", "deepseek", "antigravity"]);

export function expandHome(value, home = os.homedir()) {
  const input = String(value ?? "");
  if (input === "~") return home;
  if (input.startsWith("~/") || input.startsWith("~\\")) return path.join(home, input.slice(2));
  return input;
}

function readJsonFile(filePath) {
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch {
    return {};
  }
}

function positiveNumber(...values) {
  for (const value of values) {
    const number = Number(value);
    if (Number.isFinite(number) && number > 0) return number;
  }
  return null;
}

function resolveAgyBin(home, configured) {
  if (configured) {
    const expanded = expandHome(configured, home);
    if (path.isAbsolute(expanded) && !fs.existsSync(expanded)) return "agy";
    return expanded;
  }
  const preferred = path.join(home, ".local", "bin", "agy");
  return fs.existsSync(preferred) ? preferred : "agy";
}

function parseHostList(value) {
  if (Array.isArray(value)) {
    return value.map((item) => String(item).trim()).filter(Boolean);
  }
  if (typeof value === "string") {
    return value.split(",").map((item) => item.trim()).filter(Boolean);
  }
  return [];
}

function parseAntigravityAccounts(value) {
  if (!Array.isArray(value)) return [];
  const accounts = [];
  const seen = new Set();
  for (const item of value) {
    if (!item || typeof item !== "object") continue;
    const id = String(item.id ?? "").trim();
    const label = String(item.label ?? "").trim() || id;
    const t3ProviderId = String(item.t3ProviderId ?? "").trim();
    const ccSwitchAccountId = item.ccSwitchAccountId
      ? String(item.ccSwitchAccountId).trim()
      : null;
    const managerAccountId = item.managerAccountId
      ? String(item.managerAccountId).trim()
      : null;
    const rawEmailHash = String(item.emailHash ?? "").trim().toLowerCase();
    const emailHash = /^[a-f0-9]{64}$/.test(rawEmailHash) ? rawEmailHash : null;
    if (!id || seen.has(id)) continue;
    seen.add(id);
    accounts.push({ id, label, t3ProviderId, ccSwitchAccountId, managerAccountId, emailHash });
  }
  return accounts;
}

function parseGeminiWebAccounts(value) {
  if (!Array.isArray(value)) return [];
  const accounts = [];
  const seen = new Set();
  for (const item of value) {
    if (!item || typeof item !== "object") continue;
    const id = String(item.id ?? "").trim();
    const label = String(item.label ?? "").trim() || id;
    const rawIndex = item.accountIndex ?? item.index;
    const accountIndex = typeof rawIndex === "number" && Number.isInteger(rawIndex)
      ? String(rawIndex)
      : String(rawIndex ?? "").trim();
    if (!id || seen.has(id) || !/^\d$/.test(accountIndex)) continue;
    seen.add(id);
    accounts.push({ id, label, accountIndex });
  }
  return accounts;
}

export function claudeHash(value) {
  if (typeof value !== "string" || !value.trim() || /[\p{Cc}]/u.test(value)) return null;
  return createHash("sha256").update(value.trim().toLowerCase()).digest("hex");
}

export function safeClaudeName(value) {
  return typeof value === "string" && value.length > 0 && value.length <= 128 &&
    !/[\p{Cc}@/\\]|[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}|^sk-|bearer |cookie:/iu.test(value);
}

export function parseClaudeAccounts(raw) {
  const accounts = [];
  const validHash = (s) => typeof s === "string" && /^[a-f0-9]{64}$/.test(s) ? s : null;
  for (const item of Array.isArray(raw) ? raw : []) {
    const id = item?.id;
    if (!safeClaudeName(id) || !/^[A-Za-z0-9_-]+$/.test(id) || accounts.some((a) => a.id === id)) continue;
    accounts.push({
      id, label: safeClaudeName(item.label) ? item.label : id,
      accountUuidHash: validHash(item.accountUuidHash),
      emailHash: validHash(item.emailHash),
      ccSwitchLocalIdHash: claudeHash(item.ccSwitchLocalId),
    });
  }
  return accounts;
}

export function resolveConfig({ baseDir, env = process.env, home = os.homedir() } = {}) {
  const root = path.resolve(baseDir ?? process.cwd());
  const fileConfig = readJsonFile(path.join(root, "monitor.config.json"));
  const pick = (envKey, cfgKey) => env[envKey]?.trim() || fileConfig[cfgKey];

  const opencodexHome = expandHome(
    pick("OPENCODEX_HOME", "opencodexHome") || path.join(home, ".opencodex"),
    home,
  );
  const claudeHome = expandHome(pick("CLAUDE_HOME", "claudeHome") || "~/.claude", home);
  const ccSwitchDb = expandHome(
    pick("CC_SWITCH_DB", "ccSwitchDb") || path.join(home, ".cc-switch", "cc-switch.db"),
    home,
  );
  const t3UserdataDir = expandHome(
    pick("T3_USERDATA_DIR", "t3UserdataDir") || path.join(home, ".t3", "userdata"),
    home,
  );
  const agyAccountsFile = expandHome(
    pick("AGY_ACCOUNTS_FILE", "agyAccountsFile")
      || path.join(path.dirname(ccSwitchDb), "agy_accounts.json"),
    home,
  );
  const antigravityManagerHome = expandHome(
    pick("ANTIGRAVITY_MANAGER_HOME", "antigravityManagerHome")
      || path.join(home, ".antigravity_tools"),
    home,
  );
  const configuredAgyBin = pick("AGY_BIN", "agyBin");
  const agyBin = resolveAgyBin(home, configuredAgyBin);

  const host = pick("HOST", "host") || "127.0.0.1";
  const port = positiveNumber(pick("PORT", "port"), 8610);
  const allowedHosts = parseHostList(pick("ALLOWED_HOSTS", "allowedHosts"));

  const quotaRefreshMs = positiveNumber(
    pick("QUOTA_REFRESH_MS", "quotaRefreshMs"),
    5 * 60 * 1000,
  );
  const agyTimeoutMs = positiveNumber(
    pick("AGY_TIMEOUT_MS", "agyTimeoutMs"),
    25 * 1000,
  );
  const managerQuotaStaleMs = positiveNumber(
    pick("MANAGER_QUOTA_STALE_MS", "managerQuotaStaleMs"),
    90 * 60 * 1000,
  );
  const geminiWebRefreshMs = positiveNumber(
    pick("GEMINI_WEB_REFRESH_MS", "geminiWebRefreshMs"),
    30 * 60 * 1000,
  );
  const geminiWebTimeoutMs = positiveNumber(
    pick("GEMINI_WEB_TIMEOUT_MS", "geminiWebTimeoutMs"),
    15 * 1000,
  );
  const geminiWebKeychainTimeoutMs = positiveNumber(
    pick("GEMINI_WEB_KEYCHAIN_TIMEOUT_MS", "geminiWebKeychainTimeoutMs"),
    20 * 1000,
  );
  const openCodexApiTimeoutMs = positiveNumber(
    pick("OPENCODEX_API_TIMEOUT_MS", "openCodexApiTimeoutMs"),
    8 * 1000,
  );

  const cacheDir = path.join(root, ".cache");
  const antigravityAccounts = parseAntigravityAccounts(fileConfig.antigravityAccounts);
  const geminiWebAccounts = parseGeminiWebAccounts(fileConfig.geminiWebAccounts);
  const geminiWebCookieSource = String(
    pick("GEMINI_WEB_COOKIE_SOURCE", "geminiWebCookieSource") || "chrome",
  ).trim().toLowerCase() === "manual" ? "manual" : "chrome";
  const rawGeminiWebCookieHeader = pick("GEMINI_WEB_COOKIE_HEADER", "geminiWebCookieHeader");
  const geminiWebCookieHeader = typeof rawGeminiWebCookieHeader === "string"
    ? rawGeminiWebCookieHeader.trim() || null
    : null;
  const geminiWebChromeProfile = String(
    pick("GEMINI_WEB_CHROME_PROFILE", "geminiWebChromeProfile") || "Default",
  ).trim() || "Default";
  const rawGeminiWebChromeCookiesDb = pick("GEMINI_WEB_CHROME_COOKIES_DB", "geminiWebChromeCookiesDb");
  const geminiWebChromeCookiesDb = rawGeminiWebChromeCookiesDb
    ? expandHome(rawGeminiWebChromeCookiesDb, home)
    : null;
  const activeAntigravityAccount = pick(
    "ACTIVE_ANTIGRAVITY_ACCOUNT",
    "activeAntigravityAccount",
  ) || null;

  return {
    baseDir: root,
    publicDir: path.join(root, "public"),
    cacheDir,
    antigravityQuotaCacheFile: path.join(cacheDir, "antigravity-quota.json"),
    antigravityTimelineFile: path.join(cacheDir, "antigravity-account-timeline.json"),
    geminiWebQuotaCacheFile: path.join(cacheDir, "gemini-web-quota.json"),
    host,
    port,
    allowedHosts,
    opencodexHome,
    opencodexUsageFile: path.join(opencodexHome, "usage.jsonl"),
    opencodexAdminTokenFile: path.join(opencodexHome, "admin-api-token"),
    opencodexRuntimePortFile: path.join(opencodexHome, "runtime-port.json"),
    opencodexConfigFile: path.join(opencodexHome, "config.json"),
    opencodexUrl: pick("OPENCODEX_URL", "openCodexUrl")?.replace(/\/+$/, "") || null,
    openCodexApiTimeoutMs,
    claudeHome,
    claudeProjectsDir: path.join(claudeHome, "projects"),
    claudeJsonFile: expandHome(pick("CLAUDE_JSON_FILE", "claudeJsonFile") || "~/.claude.json", home),
    claudeAccounts: parseClaudeAccounts(fileConfig.claudeAccounts),
    ccSwitchClaudeAccountsDir: path.join(path.dirname(ccSwitchDb), "claude-accounts"),
    ccSwitchClaudeAccountsFile: path.join(path.dirname(ccSwitchDb), "claude_accounts.json"),
    ccSwitchDb,
    agyAccountsFile,
    antigravityManagerHome,
    t3UserdataDir,
    nativeAntigravityConversations: path.join(home, ".gemini", "antigravity", "conversations"),
    nativeAntigravityCliConversations: path.join(home, ".gemini", "antigravity-cli", "conversations"),
    antigravitySystemTokenFile: path.join(home, ".gemini", "jetski-standalone-oauth-token"),
    t3AgyLive: fileConfig.t3AgyLive === true,
    antigravityAccounts,
    geminiWebAccounts,
    geminiWebCookieSource,
    geminiWebCookieHeader,
    geminiWebChromeProfile,
    geminiWebChromeCookiesDb,
    geminiWebRefreshMs,
    geminiWebTimeoutMs,
    geminiWebKeychainTimeoutMs,
    activeAntigravityAccount,
    agyBin,
    quotaRefreshMs,
    agyTimeoutMs,
    managerQuotaStaleMs,
  };
}

export function parseRange(value) {
  const key = typeof value === "string" ? value.trim().toLowerCase() : "";
  return Object.hasOwn(RANGE_DEFS, key) ? RANGE_DEFS[key] : null;
}

export function parseProviderFilter(value) {
  const key = typeof value === "string" ? value.trim().toLowerCase() : "";
  return PROVIDER_FILTERS.includes(key) ? key : null;
}

export function rangeWindow(rangeDef, now = Date.now()) {
  if (!rangeDef.spanMs) return { since: null, until: null };
  return { since: now - rangeDef.spanMs, until: now };
}
