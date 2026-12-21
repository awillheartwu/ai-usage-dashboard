import { readJsonSnapshot, writeJsonSnapshot } from "../cache.mjs";
import {
  createConfiguredCookieProvider,
} from "./gemini-web-cookies.mjs";

const GEMINI_USAGE_URL = "https://gemini.google.com";
const GEMINI_USAGE_PATH = "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery";
// Query signature and variables mirror the public UsagePageSurface bundle used by
// CodexBar's "Gemini app" source. Google can change them; update both together.
const USAGE_QUERY_SIGNATURE = "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=";
const USAGE_QUERY_VARIABLES = JSON.stringify({
  g1Request: { entrypoints: ["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"] },
  workspaceRequest: { recommendationsForSurfaceRequests: [] },
  includeUsageLimits: true,
});

const WINDOW_DEFS = Object.freeze([
  { poolType: "GXU_FIVE_HOURLY", id: "gemini-web-5h", label: "5 小时", window: "5h" },
  { poolType: "GXU_WEEKLY", id: "gemini-web-weekly", label: "每周", window: "weekly" },
]);

const FORMAT_ERROR = "Gemini 网页额度响应格式发生变化，请更新查询签名";
const UNAUTHENTICATED_ERROR = "当前账号未登录 Gemini 网页或登录已失效";
const DENIED_ERROR = "当前账号无法查看 Gemini 网页额度";

export class GeminiWebQuotaError extends Error {
  constructor(message) {
    super(message);
    this.name = "GeminiWebQuotaError";
  }
}

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function asRecord(value) {
  return isRecord(value) ? value : {};
}

export function buildGeminiWebUsageUrl(accountIndex) {
  const index = accountIndex === null || accountIndex === undefined
    ? ""
    : String(accountIndex).trim();
  if (index && !/^\d$/.test(index)) {
    throw new GeminiWebQuotaError("Gemini 网页账号索引无效");
  }
  const prefix = index ? `/u/${index}` : "";
  return `${GEMINI_USAGE_URL}${prefix}${GEMINI_USAGE_PATH}`
    + `?query_signature=${encodeURIComponent(USAGE_QUERY_SIGNATURE)}`
    + `&variables=${encodeURIComponent(USAGE_QUERY_VARIABLES)}`;
}

function locateUsage(viewer) {
  if (!isRecord(viewer)) return undefined;
  const limits = viewer.if_can_see_usage_limits;
  if (isRecord(limits)) {
    const value = asRecord(limits.rpcs).getUsageInfo;
    if (value !== undefined) return { location: "nested", value };
  }
  const legacy = asRecord(viewer.rpcs).getUsageInfo;
  if (legacy !== undefined) return { location: "legacy", value: legacy };
  return undefined;
}

function errorGrpcCode(error) {
  if (!isRecord(error)) return null;
  const status = asRecord(error.extensions).status;
  const raw = isRecord(status) ? status.code : status;
  const code = Number(raw);
  return Number.isFinite(code) ? code : null;
}

function errorPathMatches(error, expected) {
  if (!isRecord(error) || !Array.isArray(error.path)) return false;
  if (error.path.length !== expected.length) return false;
  return expected.every((part, index) => error.path[index] === part);
}

function deniedNullContainer(entry) {
  const viewer = isRecord(entry?.data?.viewer) ? entry.data.viewer : null;
  if (!viewer || !Object.hasOwn(viewer, "if_can_see_usage_limits")) return false;
  if (viewer.if_can_see_usage_limits !== null) return false;
  const errors = Array.isArray(entry.errors) ? entry.errors : [];
  const denied = errors.filter((error) =>
    isRecord(error)
    && Array.isArray(error.path)
    && error.path[0] === "viewer"
    && error.path[1] === "if_can_see_usage_limits"
  );
  return denied.length > 0 && denied.every((error) => [7, 16].includes(errorGrpcCode(error)));
}

export function parseGeminiWebUsage(bodyText) {
  let text = String(bodyText ?? "").trim();
  if (!text || text.startsWith("<")) throw new GeminiWebQuotaError(UNAUTHENTICATED_ERROR);
  if (text.startsWith(")]}'")) text = text.slice(4).trim();
  let results;
  try {
    results = JSON.parse(text);
  } catch {
    throw new GeminiWebQuotaError(FORMAT_ERROR);
  }
  if (!Array.isArray(results)) throw new GeminiWebQuotaError(FORMAT_ERROR);

  const viewerEntries = results.filter((entry) =>
    isRecord(entry)
    && isRecord(entry.data)
    && Object.hasOwn(entry.data, "viewer")
  );
  if (viewerEntries.length === 0) throw new GeminiWebQuotaError(FORMAT_ERROR);

  const chosen = viewerEntries.find((entry) => locateUsage(entry.data.viewer) !== undefined)
    || viewerEntries.find(deniedNullContainer)
    || viewerEntries[0];
  const viewer = chosen.data?.viewer;
  if (viewer === null) throw new GeminiWebQuotaError(UNAUTHENTICATED_ERROR);
  if (!isRecord(viewer)) throw new GeminiWebQuotaError(FORMAT_ERROR);

  const usageLocation = locateUsage(viewer);
  const rawUsage = usageLocation?.value;
  if (rawUsage === undefined) {
    if (deniedNullContainer(chosen)) throw new GeminiWebQuotaError(DENIED_ERROR);
    throw new GeminiWebQuotaError(FORMAT_ERROR);
  }
  if (rawUsage === null) {
    const expectedPath = usageLocation.location === "nested"
      ? ["viewer", "if_can_see_usage_limits", "rpcs", "getUsageInfo"]
      : ["viewer", "rpcs", "getUsageInfo"];
    const errors = Array.isArray(chosen.errors) ? chosen.errors : [];
    const usageErrors = errors.filter((error) => errorPathMatches(error, expectedPath));
    if (usageErrors.length === 0 || !usageErrors.every((error) => [7, 16].includes(errorGrpcCode(error)))) {
      throw new GeminiWebQuotaError(FORMAT_ERROR);
    }
    throw new GeminiWebQuotaError(DENIED_ERROR);
  }
  if (!isRecord(rawUsage) || !Array.isArray(rawUsage.pools)) {
    throw new GeminiWebQuotaError(FORMAT_ERROR);
  }

  const pools = rawUsage.pools.filter(isRecord);
  const windows = [];
  for (const def of WINDOW_DEFS) {
    const pool = pools.find((item) => item.poolType === def.poolType);
    if (!pool) continue;
    const percent = pool.percentageUsed;
    if (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0) continue;
    const usedPercent = Math.min(100, percent * 100);
    let resetsAt = null;
    const rawReset = asRecord(pool.gxu).windowRefreshesAt;
    if (typeof rawReset === "string" && /^\d{4}-\d{2}-\d{2}T/.test(rawReset)) {
      const parsed = Date.parse(rawReset);
      if (Number.isFinite(parsed)) resetsAt = new Date(parsed).toISOString();
    }
    windows.push({
      id: def.id,
      label: def.label,
      window: def.window,
      remainingPercent: 100 - usedPercent,
      usedPercent,
      resetsAt,
    });
  }
  if (windows.length === 0) {
    throw new GeminiWebQuotaError("当前账号没有可用的 Gemini 网页额度窗口");
  }
  const plan = rawUsage.subscriptionTier === "TIER1" ? "Pro" : null;
  return { plan, windows };
}

async function readGeminiWebResponse(response) {
  const status = Number(response?.status || 0);
  const headers = response?.headers;
  const location = typeof headers?.get === "function" ? headers.get("location") || "" : "";
  if ([301, 302, 303, 307, 308].includes(status)) {
    let parsed = null;
    try {
      parsed = new URL(location, GEMINI_USAGE_URL);
    } catch {
      parsed = null;
    }
    const host = (parsed?.hostname || "").toLowerCase();
    const pathname = parsed?.pathname || "";
    if ((host === "google.com" || host === "www.google.com") && pathname.startsWith("/sorry")) {
      throw new GeminiWebQuotaError("Google 需要浏览器验证，请先在浏览器打开 gemini.google.com/usage 并完成验证");
    }
    if (host === "accounts.google.com") {
      throw new GeminiWebQuotaError("登录已失效，请重新登录 Chrome 中的 Gemini");
    }
    throw new GeminiWebQuotaError("Gemini 网页返回了意外跳转");
  }
  if (status === 401 || status === 403) {
    throw new GeminiWebQuotaError("登录已失效，请重新登录 Chrome 中的 Gemini");
  }
  if (status === 429) {
    throw new GeminiWebQuotaError("Gemini 网页额度查询被限流，请稍后再试");
  }
  if (status >= 500) {
    throw new GeminiWebQuotaError("Gemini 网页额度服务暂时不可用");
  }
  if (status !== 200) {
    throw new GeminiWebQuotaError(`Gemini 网页返回 HTTP ${status}`);
  }
  let text;
  try {
    text = await response.text();
  } catch {
    throw new GeminiWebQuotaError("Gemini 网页额度查询失败");
  }
  return parseGeminiWebUsage(text);
}

function friendlyError(error) {
  if (error instanceof GeminiWebQuotaError || error?.name === "GeminiWebCookieError") {
    return error.message;
  }
  if (error?.name === "TimeoutError" || error?.name === "AbortError") {
    return "Gemini 网页额度查询超时";
  }
  return "Gemini 网页额度查询失败";
}

function sanitizeWindows(windows) {
  if (!Array.isArray(windows)) return [];
  const clean = [];
  for (const def of WINDOW_DEFS) {
    const item = windows.find((entry) => isRecord(entry) && entry.id === def.id);
    if (!item) continue;
    const remainingPercent = Number(item.remainingPercent);
    const usedPercent = Number(item.usedPercent);
    if (!Number.isFinite(remainingPercent) || !Number.isFinite(usedPercent)) continue;
    clean.push({
      id: def.id,
      label: def.label,
      window: def.window,
      remainingPercent: Math.max(0, Math.min(100, remainingPercent)),
      usedPercent: Math.max(0, Math.min(100, usedPercent)),
      resetsAt: typeof item.resetsAt === "string" ? item.resetsAt : null,
    });
  }
  return clean;
}

export class GeminiWebQuotaSource {
  constructor(config = {}, {
    fetchImpl = globalThis.fetch,
    cookieProvider = null,
    now = () => Date.now(),
  } = {}) {
    this.accounts = Array.isArray(config.geminiWebAccounts) ? config.geminiWebAccounts : [];
    this.hasConfiguredAccounts = this.accounts.length > 0;
    this.cacheFile = config.geminiWebQuotaCacheFile || null;
    this.refreshMs = Number(config.geminiWebRefreshMs) > 0 ? Number(config.geminiWebRefreshMs) : 30 * 60 * 1000;
    this.timeoutMs = Number(config.geminiWebTimeoutMs) > 0 ? Number(config.geminiWebTimeoutMs) : 15000;
    this.cookieProvider = cookieProvider || createConfiguredCookieProvider(config);
    this.fetchImpl = fetchImpl;
    this.now = now;
    this.data = this.#loadData();
    this.lastErrors = new Map();
    this.lastAttemptAt = 0;
    this.inFlight = null;
    this.timer = null;
  }

  #loadData() {
    if (!this.cacheFile) return {};
    const stored = readJsonSnapshot(this.cacheFile);
    if (!isRecord(stored) || !isRecord(stored.accounts)) return {};
    const data = {};
    for (const account of this.accounts) {
      const entry = stored.accounts[account.id];
      if (!isRecord(entry)) continue;
      const observedMs = Date.parse(entry.observedAt);
      if (!Number.isFinite(observedMs)) continue;
      const windows = sanitizeWindows(entry.windows);
      if (windows.length === 0) continue;
      data[account.id] = {
        plan: typeof entry.plan === "string" ? entry.plan : null,
        windows,
        observedAt: new Date(observedMs).toISOString(),
      };
    }
    return data;
  }

  #persistSnapshot() {
    if (!this.cacheFile) return;
    const accounts = {};
    let latestMs = null;
    for (const account of this.accounts) {
      const item = this.data[account.id];
      if (!item) continue;
      accounts[account.id] = {
        plan: item.plan,
        windows: item.windows,
        observedAt: item.observedAt,
      };
      const observedMs = Date.parse(item.observedAt);
      if (Number.isFinite(observedMs) && (latestMs === null || observedMs > latestMs)) {
        latestMs = observedMs;
      }
    }
    if (latestMs === null) return;
    writeJsonSnapshot(this.cacheFile, {
      version: 1,
      observedAt: new Date(latestMs).toISOString(),
      accounts,
    });
  }

  #needsRefresh(now) {
    if (this.accounts.length === 0) return false;
    return this.accounts.some((account) => {
      const cached = this.data[account.id];
      if (!cached) {
        return this.lastAttemptAt === 0 || now - this.lastAttemptAt >= this.refreshMs;
      }
      return now - Date.parse(cached.observedAt) >= this.refreshMs;
    });
  }

  async refresh() {
    if (!this.hasConfiguredAccounts) return { ok: true, error: null, results: {} };
    if (this.inFlight) return this.inFlight;
    const run = this.#performRefresh();
    this.inFlight = run.finally(() => {
      this.inFlight = null;
    });
    return this.inFlight;
  }

  async #performRefresh() {
    const attemptedAt = this.now();
    this.lastAttemptAt = attemptedAt;
    const results = {};
    let anySuccess = false;
    let firstError = null;
    let cookieFailure = null;

    for (const account of this.accounts) {
      if (cookieFailure) {
        this.lastErrors.set(account.id, cookieFailure);
        results[account.id] = { ok: false, error: cookieFailure };
        if (!firstError) firstError = cookieFailure;
        continue;
      }

      let url;
      try {
        url = buildGeminiWebUsageUrl(account.accountIndex);
      } catch (error) {
        const message = friendlyError(error);
        this.lastErrors.set(account.id, message);
        results[account.id] = { ok: false, error: message };
        if (!firstError) firstError = message;
        continue;
      }
      let cookieHeader;
      try {
        cookieHeader = await this.cookieProvider.getCookieHeader({ url, now: attemptedAt });
      } catch (error) {
        const message = friendlyError(error);
        cookieFailure = message;
        this.lastErrors.set(account.id, message);
        results[account.id] = { ok: false, error: message };
        if (!firstError) firstError = message;
        continue;
      }

      try {
        const signal = typeof AbortSignal !== "undefined" && typeof AbortSignal.timeout === "function"
          ? AbortSignal.timeout(this.timeoutMs)
          : undefined;
        const response = await this.fetchImpl(url, {
          method: "GET",
          redirect: "manual",
          signal,
          headers: {
            Cookie: cookieHeader,
            Referer: `${GEMINI_USAGE_URL}/usage`,
            Accept: "*/*",
          },
        });
        const parsed = await readGeminiWebResponse(response);
        const observedAt = new Date(this.now()).toISOString();
        this.data[account.id] = {
          plan: parsed.plan,
          windows: sanitizeWindows(parsed.windows),
          observedAt,
        };
        this.lastErrors.delete(account.id);
        results[account.id] = { ok: true, error: null };
        anySuccess = true;
      } catch (error) {
        const message = friendlyError(error);
        this.lastErrors.set(account.id, message);
        results[account.id] = { ok: false, error: message };
        if (!firstError) firstError = message;
      }
    }

    if (anySuccess) this.#persistSnapshot();
    const ok = Object.values(results).every((result) => result.ok);
    return {
      ok,
      error: ok ? null : (firstError || "Gemini 网页额度刷新失败"),
      results,
    };
  }

  getSnapshot({ now = this.now(), triggerRefresh = false } = {}) {
    if (!this.hasConfiguredAccounts) {
      return {
        provider: "gemini-web",
        configured: false,
        status: "unavailable",
        observedAt: null,
        stale: false,
        refreshing: false,
        accounts: [],
        message: null,
      };
    }

    let refreshing = Boolean(this.inFlight);
    if (triggerRefresh && !refreshing && this.#needsRefresh(now)) {
      void this.refresh();
      refreshing = Boolean(this.inFlight);
    }

    const accounts = [];
    let latestObservedMs = null;
    let firstMessage = null;
    for (const account of this.accounts) {
      const cached = this.data[account.id];
      const lastError = this.lastErrors.get(account.id) || null;
      if (cached) {
        const observedMs = Date.parse(cached.observedAt);
        const ageMs = Math.max(0, now - observedMs);
        const attemptFailed = Boolean(lastError) && this.lastAttemptAt > observedMs;
        const stale = attemptFailed || ageMs > this.refreshMs * 2;
        const status = stale ? "stale" : "ok";
        const message = attemptFailed ? lastError : (stale ? "额度缓存较旧" : null);
        if (latestObservedMs === null || observedMs > latestObservedMs) latestObservedMs = observedMs;
        if (!firstMessage && message) firstMessage = message;
        accounts.push({
          id: account.id,
          label: account.label,
          status,
          observedAt: cached.observedAt,
          stale,
          refreshing,
          plan: cached.plan,
          windows: cached.windows,
          message,
        });
      } else {
        const status = lastError ? "error" : (refreshing ? "refreshing" : "unavailable");
        const message = lastError || (refreshing ? "正在查询 Gemini 网页额度…" : "尚未获取 Gemini 网页额度");
        if (!firstMessage && lastError) firstMessage = lastError;
        accounts.push({
          id: account.id,
          label: account.label,
          status,
          observedAt: null,
          stale: false,
          refreshing,
          plan: null,
          windows: [],
          message,
        });
      }
    }

    const okCount = accounts.filter((account) => account.status === "ok").length;
    const staleCount = accounts.filter((account) => account.status === "stale").length;
    const errorCount = accounts.filter((account) => account.status === "error").length;
    let status;
    if (okCount === accounts.length) status = "ok";
    else if (okCount === 0 && staleCount > 0 && errorCount === 0) status = refreshing ? "refreshing" : "stale";
    else if (okCount === 0 && errorCount > 0 && staleCount === 0) status = refreshing ? "refreshing" : "error";
    else if (okCount === 0 && refreshing) status = "refreshing";
    else status = "degraded";

    return {
      provider: "gemini-web",
      configured: true,
      status,
      observedAt: latestObservedMs === null ? null : new Date(latestObservedMs).toISOString(),
      stale: accounts.some((account) => account.stale),
      refreshing,
      accounts,
      message: firstMessage,
    };
  }

  warm() {
    if (!this.hasConfiguredAccounts || this.inFlight) return;
    if (this.#needsRefresh(this.now())) void this.refresh();
  }

  startAutoRefresh() {
    if (!this.hasConfiguredAccounts || this.timer) return;
    this.warm();
    this.timer = setInterval(() => {
      if (!this.inFlight) void this.refresh();
    }, this.refreshMs);
    this.timer.unref?.();
  }

  stop() {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  getStatus(now = this.now()) {
    const view = this.getSnapshot({ now, triggerRefresh: false });
    if (!view.configured) {
      return { status: "unavailable", observedAt: null, stale: false, message: null };
    }
    let status = "unavailable";
    if (view.status === "ok") status = "ok";
    else if (view.status === "refreshing") status = "refreshing";
    else if (view.status === "degraded" || view.status === "stale") status = "degraded";
    return {
      status,
      observedAt: view.observedAt,
      stale: view.stale,
      message: view.message,
    };
  }
}
