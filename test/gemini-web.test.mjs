import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { resolveConfig } from "../src/config.mjs";
import { DashboardService } from "../src/dashboard.mjs";
import {
  buildCookieHeaderFromRows,
  createChromeCookieProvider,
  deriveChromeSafeStorageKey,
  parseManualCookieHeader,
} from "../src/sources/gemini-web-cookies.mjs";
import {
  GeminiWebQuotaSource,
  buildGeminiWebUsageUrl,
  parseGeminiWebUsage,
} from "../src/sources/gemini-web-quota.mjs";

function usageEntry({ tier = "TIER1", five = 0.25, weekly = 0.1, email = null, legacy = false } = {}) {
  const usage = {
    subscriptionTier: tier,
    pools: [
      {
        poolType: "GXU_FIVE_HOURLY",
        percentageUsed: five,
        gxu: { windowRefreshesAt: "2026-12-19T00:00:00Z" },
      },
      {
        poolType: "GXU_WEEKLY",
        percentageUsed: weekly,
        gxu: { windowRefreshesAt: "2026-12-25T00:00:00Z" },
      },
      { poolType: "BOUNDED_CAP_DAILY", percentageUsed: 0 },
    ],
  };
  const viewer = legacy
    ? { rpcs: { getUsageInfo: usage } }
    : { if_can_see_usage_limits: { rpcs: { getUsageInfo: usage } } };
  if (email) viewer.email = email;
  return { data: { viewer } };
}

function usageBody(options = {}) {
  return ")]}'\n" + JSON.stringify([{ data: { someOtherChunk: true } }, usageEntry(options)]) + "\n";
}

function fakeResponse(status, body = "", headers = {}) {
  return {
    status,
    headers: {
      get(name) {
        return headers[String(name).toLowerCase()] ?? null;
      },
    },
    async text() {
      return body;
    },
  };
}

function encryptChromeCookie(value, hostKey, key, databaseVersion = 24) {
  const domainHash = databaseVersion >= 24
    ? crypto.createHash("sha256").update(hostKey).digest()
    : Buffer.alloc(0);
  const cipher = crypto.createCipheriv("aes-128-cbc", key, Buffer.alloc(16, 0x20));
  const payload = Buffer.concat([schemaPrefix(databaseVersion, domainHash), Buffer.from(value, "utf8")]);
  const encrypted = Buffer.concat([cipher.update(payload), cipher.final()]);
  return Buffer.concat([Buffer.from("v10", "utf8"), encrypted]);
}

function schemaPrefix(databaseVersion, domainHash) {
  return databaseVersion >= 24 ? domainHash : Buffer.alloc(0);
}

function chromeEpoch(ms) {
  return ((BigInt(ms) + 11644473600000n) * 1000n).toString();
}

test("resolveConfig parses Gemini web accounts, cookie source and env overrides", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-gemini-config-"));
  try {
    fs.writeFileSync(path.join(dir, "monitor.config.json"), JSON.stringify({
      geminiWebAccounts: [
        { id: "main", label: "主号", accountIndex: 0 },
        { id: "alt", label: "小号", accountIndex: "1" },
        { id: "bad", label: "坏索引", accountIndex: "10" },
        { id: "main", label: "重复", accountIndex: "2" },
      ],
      geminiWebCookieSource: "Manual",
      geminiWebCookieHeader: "  Cookie: SID=fixture  ",
    }));
    const config = resolveConfig({ baseDir: dir, env: {}, home: dir });
    assert.deepEqual(config.geminiWebAccounts, [
      { id: "main", label: "主号", accountIndex: "0" },
      { id: "alt", label: "小号", accountIndex: "1" },
    ]);
    assert.equal(config.geminiWebCookieSource, "manual");
    assert.equal(config.geminiWebCookieHeader, "Cookie: SID=fixture");
    assert.equal(config.geminiWebChromeProfile, "Default");
    assert.equal(config.geminiWebQuotaCacheFile, path.join(dir, ".cache", "gemini-web-quota.json"));
    assert.equal(config.geminiWebRefreshMs, 1800000);

    const overridden = resolveConfig({
      baseDir: dir,
      env: {
        GEMINI_WEB_COOKIE_SOURCE: "chrome",
        GEMINI_WEB_CHROME_PROFILE: "Profile 2",
        GEMINI_WEB_REFRESH_MS: "600000",
      },
      home: dir,
    });
    assert.equal(overridden.geminiWebCookieSource, "chrome");
    assert.equal(overridden.geminiWebChromeProfile, "Profile 2");
    assert.equal(overridden.geminiWebRefreshMs, 600000);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("parseGeminiWebUsage reads nested and legacy usage, clamps percentages and hides identity", () => {
  const nested = parseGeminiWebUsage(usageBody({ email: "private@example.com" }));
  assert.equal(nested.plan, "Pro");
  assert.equal(nested.windows.length, 2);
  assert.equal(nested.windows[0].id, "gemini-web-5h");
  assert.equal(nested.windows[0].window, "5h");
  assert.equal(nested.windows[0].usedPercent, 25);
  assert.equal(nested.windows[0].remainingPercent, 75);
  assert.equal(nested.windows[0].resetsAt, "2026-12-19T00:00:00.000Z");
  assert.equal(nested.windows[1].id, "gemini-web-weekly");
  assert.equal(nested.windows[1].remainingPercent, 90);
  assert.equal(JSON.stringify(nested).includes("private@example.com"), false);
  assert.equal(JSON.stringify(nested).includes("TIER1"), false);

  const legacy = parseGeminiWebUsage(")]}'\n" + JSON.stringify([usageEntry({ legacy: true, five: 1.5, weekly: 0 })]));
  assert.equal(legacy.windows[0].usedPercent, 100);
  assert.equal(legacy.windows[0].remainingPercent, 0);
  assert.equal(legacy.windows[1].remainingPercent, 100);

  assert.throws(
    () => parseGeminiWebUsage("<html><body>Sign in</body></html>"),
    /未登录 Gemini 网页/,
  );
  assert.throws(
    () => parseGeminiWebUsage(JSON.stringify([{ data: { viewer: null } }])),
    /未登录 Gemini 网页/,
  );
  assert.throws(
    () => parseGeminiWebUsage(JSON.stringify([{ data: { viewer: { rpcs: {} } } }])),
    /响应格式发生变化/,
  );

  const denied = JSON.stringify([{
    data: { viewer: { if_can_see_usage_limits: null } },
    errors: [{
      path: ["viewer", "if_can_see_usage_limits", "rpcs", "getUsageInfo"],
      extensions: { status: { code: 7 } },
    }],
  }]);
  assert.throws(() => parseGeminiWebUsage(denied), /无法查看 Gemini 网页额度/);

  const noWindows = JSON.stringify([{
    data: { viewer: { if_can_see_usage_limits: { rpcs: { getUsageInfo: { pools: [] } } } } },
  }]);
  assert.throws(() => parseGeminiWebUsage(noWindows), /没有可用的 Gemini 网页额度窗口/);
});

test("buildGeminiWebUsageUrl encodes account slot and query", () => {
  const url = new URL(buildGeminiWebUsageUrl("1"));
  assert.equal(url.origin, "https://gemini.google.com");
  assert.equal(url.pathname, "/u/1/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery");
  assert.equal(url.searchParams.get("query_signature"), "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=");
  assert.deepEqual(JSON.parse(url.searchParams.get("variables")), {
    g1Request: { entrypoints: ["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"] },
    workspaceRequest: { recommendationsForSurfaceRequests: [] },
    includeUsageLimits: true,
  });
  assert.throws(() => buildGeminiWebUsageUrl("10"), /账号索引无效/);
});

test("GeminiWebQuotaSource refreshes two accounts, persists no cookies and isolates failures", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-gemini-web-"));
  const cacheFile = path.join(dir, "gemini-web-quota.json");
  let now = Date.parse("2026-12-19T02:00:00.000Z");
  const calls = [];
  let failSecond = false;
  const fetchImpl = async (url, options) => {
    calls.push({ url, options });
    if (url.includes("/u/1/") && failSecond) {
      return fakeResponse(401, "<html>login</html>");
    }
    if (url.includes("/u/0/")) {
      return fakeResponse(200, usageBody({ five: failSecond ? 0.2 : 0.25, weekly: 0.1 }));
    }
    return fakeResponse(200, usageBody({ five: 0, weekly: 0 }));
  };
  const source = new GeminiWebQuotaSource({
    geminiWebAccounts: [
      { id: "main", label: "主号", accountIndex: "0" },
      { id: "alt", label: "小号", accountIndex: "1" },
    ],
    geminiWebQuotaCacheFile: cacheFile,
    geminiWebRefreshMs: 60000,
    geminiWebTimeoutMs: 1000,
    geminiWebCookieSource: "manual",
    geminiWebCookieHeader: "SID=super-secret; HSID=another-secret",
  }, { fetchImpl, now: () => now });

  try {
    const refreshed = await source.refresh();
    assert.equal(refreshed.ok, true);
    assert.equal(calls.length, 2);
    assert.equal(calls[0].options.headers.Cookie, "SID=super-secret; HSID=another-secret");
    assert.equal(calls[0].options.headers.Referer, "https://gemini.google.com/usage");
    assert.equal(calls[0].options.redirect, "manual");
    assert.equal(calls[0].url, buildGeminiWebUsageUrl("0"));
    assert.equal(calls[1].url, buildGeminiWebUsageUrl("1"));

    const firstView = source.getSnapshot({ now });
    assert.equal(firstView.status, "ok");
    assert.equal(firstView.accounts.length, 2);
    assert.equal(firstView.accounts[0].label, "主号");
    assert.equal(firstView.accounts[0].plan, "Pro");
    assert.equal(firstView.accounts[0].windows[0].remainingPercent, 75);
    assert.equal(firstView.accounts[1].windows[0].remainingPercent, 100);
    assert.equal(JSON.stringify(firstView).includes("super-secret"), false);
    assert.equal(JSON.stringify(firstView).includes("SID="), false);

    const persistedText = fs.readFileSync(cacheFile, "utf8");
    assert.equal(persistedText.includes("super-secret"), false);
    assert.equal(persistedText.includes("SID="), false);
    const persisted = JSON.parse(persistedText);
    assert.equal(persisted.version, 1);
    assert.equal(persisted.accounts.main.plan, "Pro");
    assert.equal(persisted.accounts.alt.windows.length, 2);
    assert.equal(persisted.accounts.alt.observedAt, new Date(now).toISOString());

    failSecond = true;
    now += 120000;
    const second = await source.refresh();
    assert.equal(second.ok, false);
    assert.match(second.error, /登录已失效/);
    assert.equal(second.results.main.ok, true);
    assert.equal(second.results.alt.ok, false);

    const secondView = source.getSnapshot({ now });
    assert.equal(secondView.status, "degraded");
    assert.equal(secondView.stale, true);
    assert.equal(secondView.accounts[0].status, "ok");
    assert.equal(secondView.accounts[0].windows[0].remainingPercent, 80);
    assert.equal(secondView.accounts[1].status, "stale");
    assert.equal(secondView.accounts[1].windows.length, 2);
    assert.equal(secondView.accounts[1].windows[0].remainingPercent, 100);
    assert.match(secondView.accounts[1].message, /登录已失效/);
    assert.equal(JSON.stringify(secondView).includes("super-secret"), false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("GeminiWebQuotaSource reports Google verification, rate limit and token failures", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-gemini-errors-"));
  try {
    const cases = [
      [fakeResponse(302, "", { location: "https://www.google.com/sorry/index?continue=x" }), /浏览器验证/],
      [fakeResponse(429, ""), /被限流/],
      [fakeResponse(503, ""), /暂时不可用/],
      [fakeResponse(200, "<html></html>"), /未登录 Gemini 网页/],
    ];
    for (const [response, matcher] of cases) {
      const source = new GeminiWebQuotaSource({
        geminiWebAccounts: [{ id: "main", label: "主号", accountIndex: "0" }],
        geminiWebQuotaCacheFile: path.join(dir, "cache-" + crypto.randomUUID() + ".json"),
        geminiWebCookieSource: "manual",
        geminiWebCookieHeader: "SID=fixture",
      }, {
        fetchImpl: async () => response,
        now: () => Date.parse("2026-12-19T02:00:00.000Z"),
      });
      const result = await source.refresh();
      assert.equal(result.ok, false);
      assert.match(result.error, matcher);
      const view = source.getSnapshot({ now: Date.parse("2026-12-19T02:00:00.000Z") });
      assert.equal(view.status, "error");
      assert.equal(view.accounts[0].status, "error");
      assert.match(view.accounts[0].message, matcher);
      assert.equal(JSON.stringify(view).includes("SID="), false);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("Chrome cookie decryption filters domains, paths and expiry without leaking values", () => {
  const key = deriveChromeSafeStorageKey("test-password");
  const now = Date.parse("2026-12-19T02:00:00.000Z");
  const future = chromeEpoch(now + 3600000);
  const past = chromeEpoch(now - 3600000);
  const rows = [
    {
      host_key: ".google.com",
      name: "SID",
      path: "/",
      is_secure: 1,
      expires_utc: future,
      value: "",
      encrypted_value: encryptChromeCookie("sid-value", ".google.com", key, 24),
    },
    {
      host_key: "gemini.google.com",
      name: "COMPASS",
      path: "/",
      is_secure: 1,
      expires_utc: future,
      value: "",
      encrypted_value: encryptChromeCookie("compass-value", "gemini.google.com", key, 24),
    },
    {
      host_key: ".google.com",
      name: "NID_EXPIRED",
      path: "/",
      is_secure: 1,
      expires_utc: past,
      value: "",
      encrypted_value: encryptChromeCookie("expired", ".google.com", key, 24),
    },
    {
      host_key: ".google.com",
      name: "SECURE0",
      path: "/",
      is_secure: 0,
      expires_utc: future,
      value: "plain-secure0",
    },
    {
      host_key: ".google.com",
      name: "OTHER_PATH",
      path: "/u/9",
      is_secure: 1,
      expires_utc: future,
      value: "other-path",
    },
    {
      host_key: "other.example.com",
      name: "OTHER_HOST",
      path: "/",
      is_secure: 1,
      expires_utc: future,
      value: "other-host",
    },
  ];
  const header = buildCookieHeaderFromRows({
    rows,
    host: "gemini.google.com",
    path: "/u/0/_/BardChatUi/graphql",
    databaseVersion: 24,
    key,
    now,
  });
  assert.match(header, /(^|; )SID=sid-value(;|$)/);
  assert.match(header, /(^|; )COMPASS=compass-value(;|$)/);
  assert.equal(header.includes("NID_EXPIRED"), false);
  assert.match(header, /(^|; )SECURE0=plain-secure0(;|$)/);
  assert.equal(header.includes("OTHER_PATH"), false);
  assert.equal(header.includes("OTHER_HOST"), false);

  const legacyRows = [{
    host_key: ".google.com",
    name: "SID",
    path: "/",
    is_secure: 1,
    expires_utc: 0,
    value: "",
    encrypted_value: encryptChromeCookie("legacy-value", ".google.com", key, 23),
  }];
  const legacyHeader = buildCookieHeaderFromRows({
    rows: legacyRows,
    host: "gemini.google.com",
    path: "/",
    databaseVersion: 23,
    key,
    now,
  });
  assert.equal(legacyHeader, "SID=legacy-value");

  const wrongKey = deriveChromeSafeStorageKey("wrong-password");
  const wrongHeader = buildCookieHeaderFromRows({
    rows: rows.slice(0, 1),
    host: "gemini.google.com",
    path: "/",
    databaseVersion: 24,
    key: wrongKey,
    now,
  });
  assert.equal(wrongHeader, "");
  assert.equal(parseManualCookieHeader("  Cookie: A=1;\n B=2  "), "A=1; B=2");
});

test("createChromeCookieProvider reads an encrypted Chrome Cookies database", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-gemini-cookies-"));
  const dbPath = path.join(dir, "Cookies");
  const now = Date.parse("2026-12-19T02:00:00.000Z");
  try {
    const key = deriveChromeSafeStorageKey("test-password");
    const db = new DatabaseSync(dbPath);
    db.exec("CREATE TABLE meta (key TEXT, value TEXT);");
    db.exec("CREATE TABLE cookies (host_key TEXT, name TEXT, path TEXT, is_secure INTEGER, expires_utc TEXT, value TEXT, encrypted_value BLOB);");
    db.prepare("INSERT INTO meta (key, value) VALUES ('version', '24')").run();
    db.prepare(
      "INSERT INTO cookies (host_key, name, path, is_secure, expires_utc, value, encrypted_value) VALUES (?, ?, ?, ?, ?, ?, ?)",
    ).run(
      ".google.com",
      "SID",
      "/",
      1,
      chromeEpoch(now + 3600000),
      "",
      encryptChromeCookie("db-sid-value", ".google.com", key, 24),
    );
    db.close();

    let keyReads = 0;
    const provider = createChromeCookieProvider({
      cookiesDb: dbPath,
      keyProvider: async () => {
        keyReads += 1;
        return "test-password";
      },
    });
    const header = await provider.getCookieHeader({
      url: buildGeminiWebUsageUrl("0"),
      now,
    });
    assert.equal(header, "SID=db-sid-value");
    const again = await provider.getCookieHeader({
      url: buildGeminiWebUsageUrl("1"),
      now,
    });
    assert.equal(again, "SID=db-sid-value");
    assert.equal(keyReads, 1);

    const missing = createChromeCookieProvider({
      cookiesDb: path.join(dir, "missing.sqlite"),
      keyProvider: async () => "test-password",
    });
    await assert.rejects(
      () => missing.getCookieHeader({ url: buildGeminiWebUsageUrl("0"), now }),
      /未找到 Chrome Cookies 数据库/,
    );
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("DashboardService exposes and refreshes optional Gemini web quota", async () => {
  const now = Date.parse("2026-12-19T02:00:00.000Z");
  const geminiView = {
    provider: "gemini-web",
    configured: true,
    status: "ok",
    observedAt: new Date(now).toISOString(),
    stale: false,
    refreshing: false,
    accounts: [{
      id: "main",
      label: "主号",
      status: "ok",
      observedAt: new Date(now).toISOString(),
      stale: false,
      refreshing: false,
      plan: "Pro",
      windows: [{ id: "gemini-web-5h", label: "5 小时", remainingPercent: 75, usedPercent: 25, resetsAt: null }],
      message: null,
    }],
    message: null,
  };
  let refreshCalls = 0;
  let stopCalls = 0;
  const geminiWebQuota = {
    hasConfiguredAccounts: true,
    getSnapshot() { return geminiView; },
    getStatus() { return { status: "ok", observedAt: geminiView.observedAt, message: null }; },
    async refresh() {
      refreshCalls += 1;
      return { ok: false, error: "Gemini 网页额度查询被限流，请稍后再试" };
    },
    stop() { stopCalls += 1; },
  };
  const service = new DashboardService({
    config: {},
    opencodex: {
      async getUsageView() {
        return {
          view: { summary: {}, models: [], providers: [], complete: true },
          status: "ok",
          updatedAt: null,
          message: null,
        };
      },
      async getQuotaPoolView() {
        return {
          codex: { status: "ok", observedAt: null, windows: [] },
          deepseek: { status: "ok", observedAt: null, balances: [] },
        };
      },
      getLogStatus() { return { status: "ok", updatedAt: null, message: null }; },
      invalidateCaches() {},
      async refreshQuotaPool() { return { codexOk: true, deepseekOk: true }; },
    },
    antigravityUsage: {
      getSummary() { return { summary: null }; },
      getModels() { return { models: [] }; },
      getStatus() { return { status: "ok", updatedAt: null, message: null }; },
    },
    antigravityQuota: {
      async refresh() { return { ok: true }; },
      getSnapshot() {
        return { status: "ok", observedAt: null, stale: false, refreshing: false, groups: [], message: null };
      },
      getStatus() { return { status: "ok", observedAt: null, message: null }; },
      stop() {},
    },
    geminiWebQuota,
  });

  const dashboard = await service.getDashboard({ range: "1d", provider: "all", now });
  assert.equal(dashboard.quotas.geminiWeb.accounts[0].label, "主号");
  assert.equal(dashboard.quotas.geminiWeb.accounts[0].windows[0].remainingPercent, 75);
  assert.ok(dashboard.sources.some((source) => source.id === "gemini-web-quota" && source.status === "ok"));

  const health = service.getHealth({ now });
  assert.ok(health.sources.some((source) => source.id === "gemini-web-quota" && source.status === "ok"));

  const refreshed = await service.refresh();
  assert.equal(refreshCalls, 1);
  assert.equal(refreshed.ok, false);
  assert.equal(refreshed.services.geminiWeb.ok, false);
  assert.match(refreshed.services.geminiWeb.error, /被限流/);
  assert.equal(refreshed.message, "部分额度刷新失败（Gemini 网页），已保留上次快照");
  assert.equal(refreshed.services.codex.ok, true);
  assert.equal(refreshed.services.antigravity.ok, true);

  service.close();
  assert.equal(stopCalls, 1);
});

test("GeminiWebQuotaSource triggers a refresh on demand and respects retry interval", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-gemini-trigger-"));
  try {
    let now = Date.parse("2026-12-19T02:00:00.000Z");
    let calls = 0;
    const source = new GeminiWebQuotaSource({
      geminiWebAccounts: [{ id: "main", label: "主号", accountIndex: "0" }],
      geminiWebQuotaCacheFile: path.join(dir, "cache.json"),
      geminiWebCookieSource: "manual",
      geminiWebCookieHeader: "SID=fixture",
    }, {
      fetchImpl: async () => {
        calls += 1;
        return fakeResponse(200, usageBody());
      },
      now: () => now,
    });
    assert.equal(source.refreshMs, 30 * 60 * 1000);
    const pending = source.getSnapshot({ now, triggerRefresh: true });
    assert.equal(pending.status, "refreshing");
    await source.inFlight;
    const ready = source.getSnapshot({ now });
    assert.equal(ready.status, "ok");
    assert.equal(calls, 1);
    source.getSnapshot({ now: now + 1000, triggerRefresh: true });
    assert.equal(calls, 1);
    assert.equal(source.inFlight, null);
    now += 29 * 60 * 1000;
    source.getSnapshot({ now, triggerRefresh: true });
    assert.equal(calls, 1);
    assert.equal(source.inFlight, null);
    const manual = await source.refresh();
    assert.equal(manual.ok, true);
    assert.equal(calls, 2);
    source.getSnapshot({ now: now + 29 * 60 * 1000, triggerRefresh: true });
    assert.equal(calls, 2);
    assert.equal(source.inFlight, null);
    source.getSnapshot({ now: now + 30 * 60 * 1000, triggerRefresh: true });
    assert.ok(source.inFlight);
    await source.inFlight;
    assert.equal(calls, 3);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
