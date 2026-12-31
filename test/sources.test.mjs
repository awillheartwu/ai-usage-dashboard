import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DashboardService } from "../src/dashboard.mjs";
import { DatabaseSync } from "node:sqlite";
import { IncrementalJsonlStore } from "../src/sources/incremental-jsonl.mjs";
import { normalizeOpenCodexEntry } from "../src/normalize.mjs";
import { AntigravityUsageSource } from "../src/sources/antigravity-usage.mjs";
import { AntigravityQuotaSource } from "../src/sources/antigravity-quota.mjs";
import { OpenCodexSource } from "../src/sources/opencodex.mjs";
import { AntigravityAccounts } from "../src/sources/antigravity-accounts.mjs";
import { AntigravityManagerQuotaSource } from "../src/sources/antigravity-manager.mjs";

function entryLine(timestamp, model = "deepseek-flash") {
  return JSON.stringify({
    timestamp,
    provider: "deepseek",
    resolvedModel: model,
    status: 200,
    usage: { inputTokens: 100, cachedInputTokens: 80, outputTokens: 10 },
  });
}

test("IncrementalJsonlStore reads full history, appended lines and truncation", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-jsonl-"));
  const file = path.join(dir, "usage.jsonl");
  try {
    fs.writeFileSync(file, entryLine(1700000000000) + "\n" + entryLine(1700000001000) + "\n");
    const store = new IncrementalJsonlStore(file, normalizeOpenCodexEntry);
    store.refresh();
    assert.equal(store.entries.length, 2);
    assert.equal(store.badLines, 0);

    fs.appendFileSync(file, entryLine(1700000002000) + "\n");
    store.refresh();
    assert.equal(store.entries.length, 3);

    const fourth = entryLine(1700000003000);
    fs.appendFileSync(file, fourth.slice(0, 25));
    store.refresh();
    assert.equal(store.entries.length, 3);
    fs.appendFileSync(file, fourth.slice(25) + "\n");
    store.refresh();
    assert.equal(store.entries.length, 4);

    fs.writeFileSync(file, entryLine(1700000004000) + "\n");
    store.refresh();
    assert.equal(store.entries.length, 1);
    assert.equal(store.entries[0].ts, 1700000004000);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

function makeAntigravityDb(dbPath) {
  const db = new DatabaseSync(dbPath);
  db.exec(`
    CREATE TABLE proxy_request_logs (
      request_id TEXT PRIMARY KEY,
      app_type TEXT NOT NULL,
      provider_id TEXT,
      created_at INTEGER NOT NULL,
      model TEXT NOT NULL,
      request_model TEXT,
      input_tokens INTEGER NOT NULL DEFAULT 0,
      output_tokens INTEGER NOT NULL DEFAULT 0,
      cache_read_tokens INTEGER NOT NULL DEFAULT 0,
      cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
      total_cost_usd TEXT NOT NULL DEFAULT '0',
      latency_ms INTEGER,
      first_token_ms INTEGER,
      status_code INTEGER,
      session_id TEXT
    );
  `);
  const insert = db.prepare(`
    INSERT INTO proxy_request_logs (
      request_id, app_type, provider_id, created_at, model, request_model,
      input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens,
      total_cost_usd, latency_ms, first_token_ms, status_code
      , session_id
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);
  insert.run("r1", "agy", "_agy_session", 1700000100, "gemini-4-neon-high", "gemini-4-neon-high", 100, 40, 500, 20, "0.5", 1000, 200, 200, "sess-1");
  insert.run("r2", "agy", "_agy_session", 1700000200, "gemini-4-carbon-medium", "gemini-4-carbon-medium", 200, 10, 0, 0, "0", 500, 50, 429, "sess-2");
  insert.run("r3", "codex", "_codex_session", 1700000150, "gpt-6", "gpt-6", 999, 99, 900, 0, "1.0", 100, 10, 200, "sess-3");
  insert.run("r4", "agy", "_agy_session", 1600000000, "old-model", "old-model", 10, 1, 0, 0, "0.1", 100, 10, 200, "sess-4");
  db.close();
}

test("three-account dashboard keeps T3 ownership and conflicts across native copies", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-three-"));
  const config = {
    ccSwitchDb: path.join(dir, "cc-switch.db"),
    t3UserdataDir: path.join(dir, "t3"),
    nativeAntigravityConversations: path.join(dir, "native"),
    antigravityTimelineFile: path.join(dir, "timeline.json"),
    antigravityAccounts: ["main", "alt", "a3"].map((id) => ({ id, label: id, t3ProviderId: id })),
  };
  const accounts = new AntigravityAccounts(config);
  const usage = new AntigravityUsageSource(config, { accounts });
  t.after(() => {
    usage.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });
  makeAntigravityDb(config.ccSwitchDb);
  const db = new DatabaseSync(config.ccSwitchDb);
  db.exec("UPDATE proxy_request_logs SET created_at = 1700000300 WHERE request_id = 'r4'");
  db.close();
  const dirs = config.antigravityAccounts.map((account) => accounts.getT3ConversationsDir(account));
  for (const folder of [...dirs, config.nativeAntigravityConversations]) {
    fs.mkdirSync(folder, { recursive: true });
  }
  for (const [i, session] of [1, 2, 4].entries()) {
    fs.writeFileSync(path.join(dirs[i], 'sess-' + session + '.db'), "");
  }
  fs.writeFileSync(path.join(config.nativeAntigravityConversations, "sess-4.db"), "");
  const service = new DashboardService({
    config, antigravityAccounts: accounts, antigravityUsage: usage,
    antigravityQuota: { getSnapshot: () => ({ groups: [] }) },
    opencodex: { getQuotaPoolView: () => ({}) },
  });
  const filter = { provider: "antigravity", now: 1700000400000 };
  for (const [account, output] of [["main", 40], ["alt", 10], ["a3", 1]]) {
    const dashboard = await service.getDashboard({ ...filter, account });
    assert.equal(dashboard.account, account);
    assert.equal(dashboard.summary.requests, 1);
    assert.equal(dashboard.summary.outputTokens, output);
    assert.deepEqual(service.getRequests({ ...filter, account }).entries.map((e) => e.accountId), [account]);
  }
  fs.writeFileSync(path.join(dirs[1], "sess-4.db"), "");
  const all = service.getRequests(filter);
  assert.equal(all.entries[0].accountId, "unknown");
  assert.equal(service.getRequests({ ...filter, account: "a3" }).total, 0);
});

test("AntigravityUsageSource reads summary, models and paged requests read-only", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-sqlite-"));
  const dbPath = path.join(dir, "cc-switch.db");
  try {
    makeAntigravityDb(dbPath);
    const source = new AntigravityUsageSource({ ccSwitchDb: dbPath });
    const rangeWindow = { since: 1700000050000, until: 1700000250000 };

    const { summary, latestAt } = source.getSummary(rangeWindow, "all");
    assert.equal(summary.requests, 2);
    assert.equal(summary.measuredRequests, 1);
    assert.equal(summary.inputTokens, 820);
    assert.equal(summary.hitTokens, 500);
    assert.equal(summary.missTokens, 320);
    assert.equal(summary.outputTokens, 50);
    assert.ok(Math.abs(summary.hitRate - (500 / 820) * 100) < 0.0001);
    assert.equal(summary.estimatedCostUsd, 0.5);
    assert.equal(summary.pricedRequests, 1);
    assert.equal(summary.unpricedRequests, 1);
    assert.equal(latestAt, 1700000200000);

    const { models } = source.getModels(rangeWindow, "antigravity");
    assert.equal(models.length, 2);
    assert.equal(models[0].provider, "antigravity");

    const page = source.queryRequests({
      rangeWindow,
      providerFilter: "all",
      limit: 1,
      offset: 0,
    });
    assert.equal(page.total, 2);
    assert.equal(page.entries.length, 1);
    assert.equal(page.entries[0].ts, 1700000200000);
    assert.equal(page.entries[0].provider, "antigravity");
    assert.equal(page.entries[0].inputTokens, 200);
    assert.equal(page.entries[0].hitTokens, 0);
    assert.equal(page.entries[0].missTokens, 200);
    assert.equal(page.entries[0].statusCode, 429);

    const excluded = source.getSummary(rangeWindow, "codex");
    assert.equal(excluded.summary.requests, 0);

    const status = source.getStatus();
    assert.equal(status.status, "ok");
    assert.equal(status.totalRows, 3);
    assert.equal(status.updatedAt, "2023-11-14T22:16:40.000Z");
    source.close();
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("AntigravityUsageSource degrades cleanly when database is missing", () => {
  const source = new AntigravityUsageSource({
    ccSwitchDb: path.join(os.tmpdir(), "ai-usage-missing-" + process.pid + ".db"),
  });
  const status = source.getStatus();
  assert.equal(status.status, "unavailable");
  assert.equal(status.message, "CC Switch 数据库不存在");
  const { summary, error } = source.getSummary({ since: null, until: null }, "all");
  assert.equal(summary.requests, 0);
  assert.equal(error, "CC Switch 数据库不存在");
});

function writeExecutable(file, content) {
  fs.writeFileSync(file, content, { mode: 0o755 });
  fs.chmodSync(file, 0o755);
}

test("AntigravityQuotaSource refreshes, persists sanitized snapshot and keeps old data on failure", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-agy-"));
  const script = path.join(dir, "fake-agy.mjs");
  const cacheFile = path.join(dir, "quota-cache.json");
  const sample = {
    status: "SUCCESS",
    command: {
      name: "usage",
      data: {
        groups: [
          {
            name: "Gemini Models",
            buckets: [
              { id: "gemini-5h", window: "5h", remaining_fraction: 0.94, reset_time: "2026-12-17T14:59:31Z" },
            ],
          },
        ],
      },
    },
  };
  try {
    writeExecutable(
      script,
      "#!/usr/bin/env node\nconsole.log(" + JSON.stringify(JSON.stringify(sample)) + ");\n",
    );
    const source = new AntigravityQuotaSource({
      agyBin: script,
      antigravityQuotaCacheFile: cacheFile,
      quotaRefreshMs: 60000,
      agyTimeoutMs: 5000,
    });
    const refreshed = await source.refresh();
    assert.equal(refreshed.ok, true);
    assert.equal(refreshed.snapshot.groups.length, 1);
    assert.ok(fs.existsSync(cacheFile));
    const persisted = JSON.parse(fs.readFileSync(cacheFile, "utf8"));
    assert.equal(persisted.version, 1);
    assert.equal(persisted.groups[0].name, "Gemini");
    assert.equal("credential" in persisted, false);

    const okView = source.getSnapshot({ now: Date.parse(refreshed.snapshot.observedAt) + 1000 });
    assert.equal(okView.status, "ok");
    assert.equal(okView.stale, false);
    assert.equal(okView.groups.length, 1);

    writeExecutable(script, "#!/usr/bin/env node\nprocess.exit(1);\n");
    const failed = await source.refresh();
    assert.equal(failed.ok, false);
    assert.equal(failed.error, "agy 额度查询失败");
    assert.equal(failed.snapshot.groups.length, 1);

    const staleView = source.getSnapshot({ now: Date.parse(refreshed.snapshot.observedAt) + 70000 });
    assert.equal(staleView.status, "stale");
    assert.equal(staleView.groups.length, 1);
    assert.equal(staleView.message, "agy 额度查询失败");
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("OpenCodexSource.refreshQuotaPool triggers active quota refresh for Codex and DeepSeek", async () => {
  const now = Date.now();
  const iso = new Date(now).toISOString();
  const calls = [];
  const source = new OpenCodexSource({
    opencodexUsageFile: path.join(os.tmpdir(), "ai-usage-unused-usage.jsonl"),
    opencodexUrl: "http://fake.invalid",
  });
  source.apiGet = async (pathname) => {
    calls.push(pathname);
    if (pathname === "/api/provider-quotas?refresh=1") {
      return {
        generatedAt: now,
        reports: [
          {
            provider: "openai",
            updatedAt: now,
            quota: { updatedAt: now, fiveHourPercent: 11, weeklyPercent: 50 },
          },
          {
            provider: "deepseek",
            updatedAt: now,
            quota: { updatedAt: now, customWindows: [{ label: "API balance (¥13.63)" }] },
          },
        ],
      };
    }
    if (pathname === "/api/quota-pool") {
      return {
        generatedAt: iso,
        providers: [
          {
            provider: "openai",
            accounts: [
              {
                plan: "plus",
                state: "available",
                windows: [
                  { id: "5h", kind: "burst_5h", usedPercent: 11, observedAt: iso },
                  { id: "weekly", kind: "weekly", usedPercent: 50, observedAt: iso },
                ],
              },
            ],
          },
          {
            provider: "deepseek",
            accounts: [],
            pooled: {
              windows: [
                {
                  id: "custom:API balance (¥13.63)",
                  kind: "custom",
                  label: "API balance (¥13.63)",
                  usedPercent: 0,
                  observedAt: iso,
                },
              ],
            },
          },
        ],
      };
    }
    throw new Error("unexpected path " + pathname);
  };

  const result = await source.refreshQuotaPool();
  assert.deepEqual(calls, ["/api/provider-quotas?refresh=1", "/api/quota-pool"]);
  assert.equal(result.codexOk, true);
  assert.equal(result.deepseekOk, true);
  assert.equal(result.poolView.codex.windows[0].remainingPercent, 89);
  assert.equal(result.poolView.deepseek.balances[0].text, "¥13.63");

  const baseGet = source.apiGet;
  source.apiGet = async (pathname) => {
    const data = await baseGet(pathname);
    if (pathname === "/api/provider-quotas?refresh=1") {
      return { ...data, reports: data.reports.filter((report) => report.provider !== "deepseek") };
    }
    return data;
  };
  const partial = await source.refreshQuotaPool();
  assert.equal(partial.codexOk, true);
  assert.equal(partial.deepseekOk, false);
});

test("AntigravityAccounts maps sessions, timelines and quota sources without leaking metadata", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-accounts-"));
  try {
    const t3Dir = path.join(dir, "t3");
    const nativeDir = path.join(dir, "native");
    const cliDir = path.join(dir, "native-cli");
    const hash = (value) => crypto.createHash("sha256").update(value).digest("hex");
    const t3Main = path.join(t3Dir, "providers", "antigravity", hash("antigravity"), "antigravity-acp", "conversations");
    const t3Alt = path.join(t3Dir, "providers", "antigravity", hash("antigravity_antigravity2"), "antigravity-acp", "conversations");
    for (const folder of [t3Main, t3Alt, nativeDir, cliDir]) {
      fs.mkdirSync(folder, { recursive: true });
    }
    fs.writeFileSync(path.join(t3Main, "sess-main.db"), "");
    fs.writeFileSync(path.join(t3Alt, "sess-alt.db"), "");
    fs.writeFileSync(path.join(nativeDir, "native-old.db"), "");
    fs.writeFileSync(path.join(nativeDir, "native-new.db"), "");
    fs.writeFileSync(path.join(cliDir, "cli-old.db"), "");

    const now = Date.now();
    const altAuthMs = now - 60 * 60 * 1000;
    const oldTime = new Date(altAuthMs - 60 * 1000);
    const newTime = new Date(altAuthMs + 60 * 1000);
    fs.utimesSync(path.join(nativeDir, "native-old.db"), oldTime, oldTime);
    fs.utimesSync(path.join(nativeDir, "native-new.db"), newTime, newTime);
    fs.utimesSync(path.join(cliDir, "cli-old.db"), oldTime, oldTime);

    const accountsFile = path.join(dir, "agy_accounts.json");
    fs.writeFileSync(accountsFile, JSON.stringify({
      version: 1,
      accounts: {
        "cc-main": {
          email: "main@example.com",
          credential: { token: "secret-main" },
          authenticated_at: Math.floor((altAuthMs - 24 * 3600 * 1000) / 1000),
          requires_reauth: false,
          last_quota: {
            queriedAt: now - 3 * 3600 * 1000,
            tiers: [
              { name: "agy_gemini_five_hour", utilization: 0, resetsAt: "2026-12-19T00:00:00Z" },
              { name: "agy_gemini_weekly", utilization: 98, resetsAt: "2026-12-20T00:00:00Z" },
              { name: "agy_third_party_five_hour", utilization: 100, resetsAt: null },
              { name: "agy_third_party_weekly", utilization: 50, resetsAt: null },
            ],
          },
        },
        "cc-alt": {
          email: "alt@example.com",
          credential: { token: "secret-alt" },
          authenticated_at: Math.floor(altAuthMs / 1000),
          requires_reauth: false,
          last_quota: {
            queriedAt: now - 60 * 1000,
            tiers: [
              { name: "agy_gemini_five_hour", utilization: 5, resetsAt: null },
              { name: "agy_gemini_weekly", utilization: 10, resetsAt: null },
              { name: "agy_third_party_five_hour", utilization: 0, resetsAt: null },
              { name: "agy_third_party_weekly", utilization: 0, resetsAt: null },
            ],
          },
        },
      },
    }));

    const accounts = new AntigravityAccounts({
      t3UserdataDir: t3Dir,
      nativeAntigravityConversations: nativeDir,
      nativeAntigravityCliConversations: cliDir,
      agyAccountsFile: accountsFile,
      antigravityTimelineFile: path.join(dir, "timeline.json"),
      antigravityAccounts: [
        { id: "main", label: "主号", t3ProviderId: "antigravity", ccSwitchAccountId: "cc-main" },
        { id: "alt", label: "小号", t3ProviderId: "antigravity_antigravity2", ccSwitchAccountId: "cc-alt" },
      ],
    });

    assert.equal(accounts.getActiveAccountId(now), "alt");
    const map = accounts.getSessionAccountMap(now);
    assert.equal(map.get("sess-main"), "main");
    assert.equal(map.get("sess-alt"), "alt");
    assert.equal(map.get("native-old"), "main");
    assert.equal(map.get("native-new"), "alt");
    assert.equal(map.get("cli-old"), "main");

    const liveSnapshot = {
      status: "ok",
      observedAt: new Date(now).toISOString(),
      accountId: "alt",
      stale: false,
      refreshing: false,
      groups: [{ name: "Gemini", buckets: [{ id: "gemini-5h", label: "5 小时", remainingPercent: 95, usedPercent: 5 }] }],
      message: null,
    };
    const view = accounts.buildQuotaView(liveSnapshot, now);
    assert.equal(view.accounts.length, 2);
    const mainView = view.accounts.find((account) => account.id === "main");
    const altView = view.accounts.find((account) => account.id === "alt");
    assert.equal(mainView.source, "cache");
    assert.equal(mainView.cached, true);
    assert.equal(mainView.active, false);
    assert.equal(mainView.groups[0].buckets[0].remainingPercent, 100);
    assert.equal(mainView.groups[0].buckets[1].remainingPercent, 2);
    assert.equal(altView.source, "live");
    assert.equal(altView.cached, false);
    assert.equal(altView.active, true);
    assert.equal(altView.groups[0].buckets[0].remainingPercent, 95);
    assert.equal(JSON.stringify(view).includes("example.com"), false);
    assert.equal(JSON.stringify(view).includes("secret-"), false);

    const timeline = JSON.parse(fs.readFileSync(path.join(dir, "timeline.json"), "utf8"));
    assert.equal(timeline.entries[0].accountId, "main");
    assert.equal(timeline.entries.at(-1).accountId, "alt");

    const switchTime = now + 60 * 1000;
    const storedAccounts = JSON.parse(fs.readFileSync(accountsFile, "utf8"));
    storedAccounts.accounts["cc-main"].last_quota.queriedAt = switchTime;
    fs.writeFileSync(accountsFile, JSON.stringify(storedAccounts));
    assert.equal(accounts.getActiveAccountId(switchTime + 1000), "main");
    const switched = accounts.getState(switchTime + 1000);
    assert.equal(switched.activeId, "main");
    assert.equal(switched.timeline.at(-1).accountId, "main");
    const afterSwitch = path.join(nativeDir, "native-after-switch.db");
    fs.writeFileSync(afterSwitch, "");
    const afterSwitchTime = new Date(switchTime + 1000);
    fs.utimesSync(afterSwitch, afterSwitchTime, afterSwitchTime);
    assert.equal(accounts.getSessionAccountMap(switchTime + 2000).get("native-after-switch"), "main");
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("AntigravityManagerQuotaSource reads only whitelisted quota snapshots", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-manager-"));
  try {
    const managerHome = path.join(dir, "manager");
    const accountsDir = path.join(managerHome, "accounts");
    fs.mkdirSync(accountsDir, { recursive: true });
    const now = Date.parse("2026-12-19T00:00:00.000Z");
    fs.writeFileSync(path.join(managerHome, "accounts.json"), JSON.stringify({
      version: "2.0",
      accounts: [{ id: "mgr-main", email: "main@example.com" }],
      current_account_id: "mgr-alt",
    }));
    const quotaGroups = (fraction) => ({
      models: [],
      quota_groups: [
        {
          display_name: "Gemini Models",
          buckets: [
            {
              bucket_id: "gemini-5h",
              window: "5h",
              remaining_fraction: fraction,
              reset_time: "2026-12-19T05:00:00Z",
            },
          ],
        },
      ],
    });
    fs.writeFileSync(path.join(accountsDir, "mgr-main.json"), JSON.stringify({
      id: "mgr-main",
      email: "main@example.com",
      name: "Private Name",
      token: { access_token: "secret-main", refresh_token: "secret-refresh" },
      device_profile: { machine_id: "private-machine" },
      quota: { ...quotaGroups(0.5), last_updated: Math.floor((now - 10 * 60 * 1000) / 1000) },
    }));
    fs.writeFileSync(path.join(accountsDir, "mgr-alt.json"), JSON.stringify({
      id: "mgr-alt",
      email: "alt@example.com",
      token: { access_token: "secret-alt", refresh_token: "secret-refresh-alt" },
      quota: { ...quotaGroups(0.75), last_updated: Math.floor((now - 5 * 60 * 1000) / 1000) },
    }));

    const source = new AntigravityManagerQuotaSource({
      antigravityManagerHome: managerHome,
      managerQuotaStaleMs: 90 * 60 * 1000,
      antigravityAccounts: [
        { id: "main", managerAccountId: "mgr-main" },
        { id: "alt", managerAccountId: "mgr-alt" },
        { id: "unmapped" },
      ],
    });

    const snapshot = source.getSnapshot({ now });
    assert.equal(snapshot.configured, true);
    assert.equal(snapshot.status, "ok");
    assert.equal(snapshot.hasData, true);
    assert.equal(snapshot.activeAccountId, undefined);
    assert.equal(snapshot.accounts.main.groups[0].buckets[0].remainingPercent, 50);
    assert.equal(snapshot.accounts.alt.groups[0].buckets[0].remainingPercent, 75);
    assert.equal(snapshot.accounts.unmapped, undefined);
    assert.equal(JSON.stringify(snapshot).includes("example.com"), false);
    assert.equal(JSON.stringify(snapshot).includes("secret-"), false);
    assert.equal(JSON.stringify(snapshot).includes("private-machine"), false);

    const stale = source.getSnapshot({ now: now + 100 * 60 * 1000 });
    assert.equal(stale.status, "stale");
    assert.equal(stale.stale, true);
    assert.equal(stale.accounts.main.stale, true);

    fs.rmSync(path.join(accountsDir, "mgr-alt.json"));
    const partial = source.getSnapshot({ now });
    assert.equal(partial.status, "degraded");
    assert.equal(partial.hasData, true);
    assert.match(partial.message, /尚无/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("AntigravityAccounts attributes T3 sessions by login logs and token identity", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-t3-auth-"));
  try {
    const t3Dir = path.join(dir, "t3");
    const hash = (value) => crypto.createHash("sha256").update(value).digest("hex");
    const emailHash = (value) => hash(value.trim().toLowerCase());
    const profile = (providerId) => path.join(
      t3Dir,
      "providers",
      "antigravity",
      hash(providerId),
      "antigravity-acp",
    );
    const profileMain = profile("antigravity");
    const profileAlt = profile("antigravity_antigravity2");
    const profileShared = profile("antigravity_extra");
    for (const base of [profileMain, profileAlt, profileShared]) {
      fs.mkdirSync(path.join(base, "conversations"), { recursive: true });
      fs.mkdirSync(path.join(base, "log"), { recursive: true });
    }
    const sLog = "11111111-1111-4111-8111-111111111111";
    const sProfileToken = "22222222-2222-4222-8222-222222222222";
    const sSharedToken = "33333333-3333-4333-8333-333333333333";
    const sConflict = "44444444-4444-4444-8444-444444444444";
    fs.writeFileSync(path.join(profileMain, "conversations", sLog + ".db"), "");
    fs.writeFileSync(path.join(profileMain, "conversations", sConflict + ".db"), "");
    fs.writeFileSync(path.join(profileAlt, "conversations", sProfileToken + ".db"), "");
    fs.writeFileSync(path.join(profileShared, "conversations", sSharedToken + ".db"), "");
    fs.writeFileSync(path.join(profileMain, "log", "acp-server-1.log"), [
      "I1219 03:06:26.000001 1 server_oauth.go:385] applyAuthResult: email=alt.user@example.com, authMethod=consumer, quotaProject=",
      "I1219 03:06:26.000002 1 server.go:1] prompt text mentioned main.user@example.com without auth marker",
      "I1219 03:06:26.000003 1 updates.go:909] Advertising 21 slash commands for session " + sLog,
      "I1219 03:06:26.000004 1 server.go:2274] Sending user message to conversation " + sLog + " (items=2)",
      "I1219 03:06:26.000005 1 server.go:2274] Sending user message to conversation " + sConflict + " (items=1)",
    ].join("\n"));
    fs.writeFileSync(path.join(profileMain, "log", "acp-server-2.log"), [
      "I1219 04:00:00.000001 1 server_oauth.go:385] applyAuthResult: email=main.user@example.com, authMethod=consumer, quotaProject=",
      "I1219 04:00:00.000002 1 server.go:2274] Sending user message to conversation " + sConflict + " (items=1)",
    ].join("\n"));
    fs.writeFileSync(path.join(profileAlt, "antigravity-oauth-token"), JSON.stringify({
      token: { access_token: "secret-access-token", refresh_token: "secret-refresh-token" },
      auth_method: "consumer",
      id_token_email: "main.user@example.com",
    }));
    const systemTokenFile = path.join(dir, "jetski-standalone-oauth-token");
    fs.writeFileSync(systemTokenFile, JSON.stringify({
      token: { refresh_token: "secret-system-token" },
      id_token_email: "alt.user@example.com",
    }));

    const accounts = new AntigravityAccounts({
      t3UserdataDir: t3Dir,
      nativeAntigravityConversations: path.join(dir, "native-empty"),
      nativeAntigravityCliConversations: path.join(dir, "native-cli-empty"),
      agyAccountsFile: path.join(dir, "missing-agy-accounts.json"),
      antigravityTimelineFile: path.join(dir, "timeline.json"),
      antigravitySystemTokenFile: systemTokenFile,
      antigravityAccounts: [
        {
          id: "main",
          label: "主号",
          t3ProviderId: "antigravity",
          ccSwitchAccountId: "cc-main",
          managerAccountId: null,
          emailHash: emailHash("main.user@example.com"),
        },
        {
          id: "alt",
          label: "小号",
          t3ProviderId: "antigravity_antigravity2",
          ccSwitchAccountId: "cc-alt",
          managerAccountId: null,
          emailHash: emailHash("alt.user@example.com"),
        },
      ],
    });

    const map = accounts.getSessionAccountMap(Date.now());
    assert.equal(map.get(sLog), "alt");
    assert.equal(map.get(sProfileToken), "main");
    assert.equal(map.get(sSharedToken), "alt");
    assert.equal(map.has(sConflict), false);
    const serialized = JSON.stringify([...map.entries()]);
    assert.equal(serialized.includes("example.com"), false);
    assert.equal(serialized.includes("secret-"), false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("AntigravityAccounts matches live quota windows and prevents duplicate account quotas", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-manager-merge-"));
  try {
    const accountsFile = path.join(dir, "agy_accounts.json");
    const now = Date.parse("2026-12-19T00:00:00.000Z");
    fs.writeFileSync(accountsFile, JSON.stringify({
      version: 1,
      accounts: {
        "cc-main": {
          last_quota: {
            queriedAt: now - 3 * 60 * 60 * 1000,
            tiers: [
              { name: "agy_gemini_five_hour", utilization: 10 },
              { name: "agy_gemini_weekly", utilization: 20 },
            ],
          },
        },
        "cc-alt": {
          last_quota: {
            queriedAt: now - 4 * 60 * 60 * 1000,
            tiers: [
              { name: "agy_gemini_five_hour", utilization: 90 },
              { name: "agy_gemini_weekly", utilization: 95 },
            ],
          },
        },
      },
    }));
    const accounts = new AntigravityAccounts({
      t3UserdataDir: path.join(dir, "t3"),
      nativeAntigravityConversations: path.join(dir, "native"),
      nativeAntigravityCliConversations: path.join(dir, "native-cli"),
      agyAccountsFile: accountsFile,
      antigravityTimelineFile: path.join(dir, "timeline.json"),
      antigravityAccounts: [
        { id: "main", label: "主号", t3ProviderId: "antigravity", ccSwitchAccountId: "cc-main", managerAccountId: "mgr-main" },
        { id: "alt", label: "小号", t3ProviderId: "antigravity_antigravity2", ccSwitchAccountId: "cc-alt", managerAccountId: "mgr-alt" },
      ],
    });
    const mainGroups = (fiveHourReset) => [
      {
        name: "Gemini",
        buckets: [
          { id: "gemini-5h", remainingPercent: 100, usedPercent: 0, resetsAt: fiveHourReset },
          { id: "gemini-weekly", remainingPercent: 1.2288, usedPercent: 98.7712, resetsAt: "2026-12-20T02:22:36.000Z" },
        ],
      },
      {
        name: "Claude / GPT",
        buckets: [
          { id: "3p-5h", remainingPercent: 1.7875, usedPercent: 98.2125, resetsAt: null },
          { id: "3p-weekly", remainingPercent: 0, usedPercent: 100, resetsAt: "2026-12-25T10:21:41.000Z" },
        ],
      },
    ];
    const altGroups = [
      {
        name: "Gemini",
        buckets: [
          { id: "gemini-5h", remainingPercent: 99.6335, usedPercent: 0.3665, resetsAt: "2026-12-18T20:32:07.000Z" },
          { id: "gemini-weekly", remainingPercent: 99.9084, usedPercent: 0.0916, resetsAt: "2026-12-25T15:32:07.000Z" },
        ],
      },
      {
        name: "Claude / GPT",
        buckets: [
          { id: "3p-5h", remainingPercent: 100, usedPercent: 0, resetsAt: "2026-12-18T21:42:45.000Z" },
          { id: "3p-weekly", remainingPercent: 100, usedPercent: 0, resetsAt: null },
        ],
      },
    ];
    const liveSnapshot = {
      status: "ok",
      observedAt: new Date(now - 60 * 1000).toISOString(),
      accountId: "alt",
      stale: false,
      refreshing: false,
      groups: mainGroups("2026-12-18T21:46:15.000Z"),
      message: null,
    };
    const managerSnapshot = {
      accounts: {
        main: {
          observedAt: new Date(now - 10 * 60 * 1000).toISOString(),
          stale: false,
          groups: mainGroups("2026-12-18T21:42:47.000Z"),
          message: null,
        },
        alt: {
          observedAt: new Date(now - 5 * 60 * 1000).toISOString(),
          stale: false,
          groups: altGroups,
          message: null,
        },
      },
    };

    const view = accounts.buildQuotaView(liveSnapshot, now, managerSnapshot);
    const mainView = view.accounts.find((account) => account.id === "main");
    const altView = view.accounts.find((account) => account.id === "alt");
    assert.equal(view.activeAccountId, "main");
    assert.equal(mainView.active, true);
    assert.equal(altView.active, false);
    assert.equal(mainView.source, "live");
    assert.equal(mainView.groups[0].buckets[1].remainingPercent, 1.2288);
    assert.equal(altView.source, "manager");
    assert.equal(altView.cached, false);
    assert.equal(altView.groups[0].buckets[1].remainingPercent, 99.9084);
    assert.notDeepEqual(mainView.groups, altView.groups);

    const staleLive = {
      ...liveSnapshot,
      observedAt: new Date(now - 30 * 60 * 1000).toISOString(),
      stale: true,
    };
    const fresherManager = {
      ...managerSnapshot,
      accounts: {
        ...managerSnapshot.accounts,
        main: {
          ...managerSnapshot.accounts.main,
          observedAt: new Date(now - 2 * 60 * 1000).toISOString(),
        },
      },
    };
    const freshest = accounts.buildQuotaView(staleLive, now, fresherManager);
    const freshestMain = freshest.accounts.find((account) => account.id === "main");
    assert.equal(freshestMain.source, "manager");
    assert.equal(freshestMain.groups[0].buckets[1].remainingPercent, 1.2288);
    assert.equal(freshest.activeAccountId, "main");
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
