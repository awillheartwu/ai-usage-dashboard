import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { claudeHash, resolveConfig } from "../src/config.mjs";
import { DashboardService } from "../src/dashboard.mjs";
import { ClaudeUsageSource } from "../src/sources/claude-usage.mjs";
import { ClaudeQuotaSource } from "../src/sources/claude-quota.mjs";

function fixture(t, claudeAccounts = []) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "usage-fixture-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const save = (file, value) => {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, typeof value === "string" ? value : JSON.stringify(value));
  };
  save(path.join(home, "monitor.config.json"), { claudeAccounts });
  const config = resolveConfig({ home, baseDir: home, env: {} });
  return { config, save, usage: new ClaudeUsageSource(config), quota: new ClaudeQuotaSource(config) };
}

const now = 1700000000000;
function line(output, model = "claude-sonnet-4-6") {
  return JSON.stringify({
    type: "assistant", sessionId: "sample-session", timestamp: new Date(now).toISOString(),
    message: { id: model + "-sample", model, usage: {
      input_tokens: 3, cache_read_input_tokens: 7, cache_creation_input_tokens: 5, output_tokens: output,
    } },
  }) + "\n";
}

test("Claude streams update in place, omit partial lines, classify models and price cache writes", (t) => {
  const { config, save, usage } = fixture(t);
  const file = path.join(config.claudeProjectsDir, "project/subagents/sample.jsonl");
  save(file, line(2) + line(4) + line(1) + line(5, "<synthetic>") + line(5, "ds4-test") + line(2, "o3"));
  const { summary } = usage.getSummary({}, "claude");
  assert.equal(summary.requests, 1);
  assert.equal(summary.inputTokens, 15);
  assert.equal(summary.hitTokens, 7);
  assert.equal(summary.missTokens, 8);
  assert.equal(summary.outputTokens, 4);
  assert.equal(summary.estimatedCostUsd, (9 + 2.1 + 18.75 + 60) / 1e6);
  assert.equal(usage.getSummary({}, "deepseek").summary.requests, 1);
  assert.equal(usage.getSummary({}, "codex").summary.requests, 1);
  fs.appendFileSync(file, line(4) + line(9).trimEnd());
  assert.equal(usage.getSummary({}, "claude").summary.outputTokens, 4);
  fs.appendFileSync(file, "\n");
  const result = usage.queryRequests({ rangeWindow: {}, providerFilter: "claude" });
  assert.equal(result.total, 1);
  assert.equal(result.entries[0].outputTokens, 9);
  assert.ok(!JSON.stringify(result).includes("sample"));
  save(file, line(1));
  assert.equal(usage.getSummary({}).summary.outputTokens, 1);
});

function cache(uuid, fetchedAtMs, emailAddress) {
  return {
    oauthAccount: { organizationType: "claude_pro", emailAddress },
    cachedUsageUtilization: { accountUuid: uuid, fetchedAtMs, utilization: {
      five_hour: { utilization: 15, utilization_precise: 0 },
      limits: [{ kind: "weekly_all", percent_precise: 20.5 }],
      seven_day_opus: { utilization: 110 },
    } },
  };
}

test("Claude quota resolves hashes, orders accounts, deduplicates by UUID and redacts identity", (t) => {
  const uuid = randomUUID(), email = "sample" + "@example.invalid";
  const { config, save, quota } = fixture(t, [
    { id: "alt", ccSwitchLocalId: "other" },
    { id: "main", label: "主号", accountUuidHash: claudeHash(uuid) },
    { id: uuid, label: email },
  ]);
  const ccs = (key) => path.join(config.ccSwitchClaudeAccountsDir, key, "config/.claude.json");
  save(config.claudeJsonFile, cache(uuid, now, email));
  save(ccs("alias"), cache(uuid, now / 1000, email));
  save(ccs("other"), cache("other", now - 4000000));
  const snapshot = quota.getSnapshot({ now });
  assert.deepEqual(snapshot.accounts.map((a) => a.id), ["alt", "main"]);
  const [alt, main] = snapshot.accounts;
  assert.equal(main.source, "claude-cache");
  assert.equal(main.plan, "Pro");
  assert.equal(main.label, "主号");
  assert.equal(alt.status, "stale");
  assert.deepEqual(main.windows.map((w) => w.remainingPercent), [100, 79.5, 0]);
  for (const value of [uuid, email, config.baseDir]) assert.ok(!JSON.stringify(snapshot).includes(value));
  save(ccs("alias"), cache(uuid, now + 1000, email));
  assert.equal(quota.getSnapshot({ now }).accounts[1].source, "ccs-cache");
});

test("Claude dashboard sources are optional, filter requests and refresh from disk", async (t) => {
  const { config, save, usage, quota } = fixture(t);
  const service = new DashboardService({
    config, claudeUsage: usage, claudeQuota: quota,
    opencodex: {
      getUsageView: () => ({ view: {}, status: "ok" }), getQuotaPoolView: () => ({}),
      queryLogs: () => ({ total: 0, entries: [] }), getLogStatus: () => ({}),
      invalidateCaches() {}, refreshQuotaPool: () => ({ codexOk: true, deepseekOk: true }),
    },
    antigravityUsage: { getStatus: () => ({}), getModels: () => ({}), getSummary: () => ({}) },
    antigravityQuota: { getStatus: () => ({}), getSnapshot: () => ({}), refresh: () => ({ ok: true }) },
  });
  const args = { now, provider: "claude", range: "all" };
  assert.equal((await service.getDashboard(args)).quotas.claude, undefined);
  assert.equal((await service.refresh()).ok, true);
  save(config.claudeJsonFile, cache("one", now));
  save(path.join(config.claudeProjectsDir, "session.jsonl"), line(7) + line(5, "deepseek-chat"));
  const dashboard = await service.getDashboard(args);
  assert.equal(dashboard.quotas.claude.status, "ok");
  assert.equal(dashboard.summary.requests, 1);
  assert.equal(dashboard.models[0].outputTokens, 7);
  assert.equal(service.getRequests(args).total, 1);
  assert.equal(service.getHealth({ now }).sources.filter((s) => s.id.startsWith("claude")).length, 2);
  assert.equal((await service.refresh()).services.claude.ok, true);
});

test("A local-ID mapping survives selection of a newer primary copy", (t) => {
  const { config, save, quota } = fixture(t, [{ id: "main", ccSwitchLocalId: "alias" }]);
  save(config.claudeJsonFile, cache("same", now));
  save(path.join(config.ccSwitchClaudeAccountsDir, "alias/config/.claude.json"), cache("same", now - 1));
  const { accounts } = quota.getSnapshot({ now });
  assert.deepEqual(accounts.map((a) => a.id), ["main"]);
  assert.equal(accounts[0].source, "claude-cache");
});

test("Claude rejects symlinked config directories, classifies prefixed models and deduplicates OpenCodex overlap", async (t) => {
  const { config, save, usage, quota } = fixture(t);
  const outside = path.join(config.baseDir, "outside");
  save(path.join(outside, ".claude.json"), cache("escaped", now));
  const ccsAcct = path.join(config.ccSwitchClaudeAccountsDir, "symacct");
  fs.mkdirSync(ccsAcct, { recursive: true });
  fs.symlinkSync(outside, path.join(ccsAcct, "config"));
  assert.equal(quota.getSnapshot({ now }).accounts.length, 0);

  save(
    path.join(config.claudeProjectsDir, "mix.jsonl"),
    line(4, "openai/gpt-5") + line(6, "claude-sonnet-4-6") + line(8, "deepseek-chat"),
  );
  assert.equal(usage.getSummary({}, "codex").summary.requests, 1);

  const openEntry = {
    source: "opencodex", provider: "deepseek", upstreamProvider: "deepseek",
    model: "deepseek-chat", ts: now + 5000, statusCode: 200, durationMs: 1200,
    firstOutputMs: 300, inputTokens: 15, hitTokens: 7, missTokens: 8,
    cacheCreationTokens: 5, outputTokens: 8, reasoningTokens: null, estimatedCostUsd: null,
  };
  const service = new DashboardService({
    config, claudeUsage: usage, claudeQuota: quota,
    opencodex: {
      getUsageView: () => ({
        view: {
          summary: { requests: 1, measuredRequests: 1, inputTokens: 15, hitTokens: 7, missTokens: 8, cachedInputTokens: 7, cacheCreationInputTokens: 5, outputTokens: 8, hitRate: 700 / 15, estimatedCostUsd: null, pricedRequests: 0, unpricedRequests: 1 },
          models: [{ provider: "deepseek", model: "deepseek-chat", requests: 1, measuredRequests: 1, inputTokens: 15, hitTokens: 7, missTokens: 8, outputTokens: 8, hitRate: 700 / 15, estimatedCostUsd: null, unpricedRequests: 1 }],
          providers: [{ provider: "deepseek", requests: 1, measuredRequests: 1, inputTokens: 15, hitTokens: 7, missTokens: 8, outputTokens: 8, hitRate: 700 / 15, estimatedCostUsd: null, unpricedRequests: 1 }],
          complete: true,
        },
        status: "ok",
      }),
      getQuotaPoolView: () => ({}),
      queryLogs: () => ({ total: 1, entries: [openEntry] }),
      getLogStatus: () => ({ status: "ok" }),
      invalidateCaches() {},
      refreshQuotaPool: () => ({ codexOk: true, deepseekOk: true }),
    },
    antigravityUsage: { getStatus: () => ({ status: "ok" }), getModels: () => ({ models: [] }), getSummary: () => ({ summary: null }), queryRequests: () => ({ total: 0, entries: [] }) },
    antigravityQuota: { getStatus: () => ({ status: "ok" }), getSnapshot: () => ({ status: "ok", groups: [] }), refresh: () => ({ ok: true }) },
  });

  const dash = await service.getDashboard({ now, provider: "all", range: "all" });
  // 1 OpenCodex deepseek + 1 Claude claude-sonnet-4-6 + 1 Claude openai/gpt-5 (duplicate deepseek removed)
  assert.equal(dash.summary.requests, 3);
  assert.deepEqual(dash.providers.map((p) => p.provider).sort(), ["claude", "codex", "deepseek"]);
  const reqs = service.getRequests({ now, provider: "all", range: "all" });
  assert.equal(reqs.total, 3);
});
