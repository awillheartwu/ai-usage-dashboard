import test from "node:test";
import assert from "node:assert/strict";
import {
  canonicalProvider,
  combineSummaries,
  emptySummary,
  normalizeAgyUsageJson,
  normalizeAntigravityManagerQuota,
  normalizeOpenCodexEntry,
  normalizeOpenCodexQuotaPool,
  normalizeOpenCodexUsageResponse,
} from "../src/normalize.mjs";

test("canonicalProvider maps upstream providers to dashboard groups", () => {
  assert.equal(canonicalProvider("openai"), "codex");
  assert.equal(canonicalProvider("deepseek"), "deepseek");
  assert.equal(canonicalProvider("ds4"), "deepseek");
  assert.equal(canonicalProvider("agy"), "antigravity");
  assert.equal(canonicalProvider("unknown"), "other");
});

test("normalizeOpenCodexEntry keeps OpenCodex token semantics", () => {
  const entry = normalizeOpenCodexEntry({
    timestamp: 1700000000000,
    provider: "deepseek",
    resolvedModel: "deepseek-flash",
    status: 200,
    durationMs: 1234,
    firstOutputMs: 120,
    usage: {
      inputTokens: 1000,
      cachedInputTokens: 800,
      outputTokens: 50,
      reasoningOutputTokens: 10,
      cacheCreationInputTokens: 0,
    },
  });
  assert.equal(entry.provider, "deepseek");
  assert.equal(entry.model, "deepseek-flash");
  assert.equal(entry.inputTokens, 1000);
  assert.equal(entry.hitTokens, 800);
  assert.equal(entry.missTokens, 200);
  assert.equal(entry.outputTokens, 50);
  assert.equal(entry.reasoningTokens, 10);

  const errorEntry = normalizeOpenCodexEntry({
    timestamp: 1700000000001,
    provider: "openai",
    model: "gpt-6-luna",
    status: 429,
  });
  assert.equal(errorEntry.provider, "codex");
  assert.equal(errorEntry.inputTokens, null);
  assert.equal(errorEntry.hitTokens, null);
  assert.equal(errorEntry.statusCode, 429);
});

test("normalizeOpenCodexUsageResponse groups providers and honors filters", () => {
  const data = {
    generatedAt: 1700000000000,
    providers: [
      {
        provider: "openai",
        requests: 10,
        measuredRequests: 9,
        inputTokens: 1000,
        cachedInputTokens: 800,
        cacheCreationInputTokens: 0,
        outputTokens: 100,
        estimatedCostUsd: 1.2,
        pricedRequests: 9,
        unpricedRequests: 1,
      },
      {
        provider: "deepseek",
        requests: 5,
        measuredRequests: 5,
        inputTokens: 500,
        cachedInputTokens: 400,
        outputTokens: 20,
        estimatedCostUsd: 0.1,
        pricedRequests: 5,
        unpricedRequests: 0,
      },
      {
        provider: "ds4",
        requests: 2,
        measuredRequests: 2,
        inputTokens: 100,
        cachedInputTokens: 50,
        outputTokens: 5,
        estimatedCostUsd: 0.01,
        pricedRequests: 2,
        unpricedRequests: 0,
      },
      {
        provider: "unknown",
        requests: 1,
        measuredRequests: 0,
        inputTokens: 0,
        cachedInputTokens: 0,
        outputTokens: 0,
        pricedRequests: 0,
        unpricedRequests: 1,
      },
    ],
    models: [
      { provider: "openai", model: "gpt-6.3-astra", requests: 10, inputTokens: 1000, cachedInputTokens: 800, outputTokens: 100, estimatedCostUsd: 1.2, unpricedRequests: 1 },
      { provider: "deepseek", model: "deepseek-flash", requests: 5, inputTokens: 500, cachedInputTokens: 400, outputTokens: 20, estimatedCostUsd: 0.1 },
      { provider: "ds4", model: "deepseek-v4-flash", requests: 2, inputTokens: 100, cachedInputTokens: 50, outputTokens: 5, estimatedCostUsd: 0.01 },
      { provider: "unknown", model: "unknown", requests: 1, inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, unpricedRequests: 1 },
    ],
    historyTruncated: false,
    entriesTruncated: false,
  };

  const all = normalizeOpenCodexUsageResponse(data, "all");
  assert.equal(all.summary.requests, 18);
  assert.equal(all.summary.inputTokens, 1600);
  assert.equal(all.summary.hitTokens, 1250);
  assert.equal(all.summary.missTokens, 350);
  assert.equal(all.summary.estimatedCostUsd, 1.31);
  assert.equal(all.complete, true);
  assert.equal(all.models.length, 4);

  const codex = normalizeOpenCodexUsageResponse(data, "codex");
  assert.equal(codex.summary.requests, 10);
  assert.equal(codex.models.length, 1);
  assert.equal(codex.models[0].provider, "codex");

  const deepseek = normalizeOpenCodexUsageResponse(data, "deepseek");
  assert.equal(deepseek.summary.requests, 7);
  assert.equal(deepseek.summary.inputTokens, 600);
  assert.equal(deepseek.models.length, 2);

  const antigravity = normalizeOpenCodexUsageResponse(data, "antigravity");
  assert.equal(antigravity.summary.requests, 0);
  assert.equal(antigravity.models.length, 0);

  const truncated = normalizeOpenCodexUsageResponse({ ...data, entriesTruncated: true }, "all");
  assert.equal(truncated.complete, false);
});

test("combineSummaries computes a weighted cache hit rate", () => {
  const combined = combineSummaries(
    { ...emptySummary(), requests: 2, inputTokens: 100, hitTokens: 80, missTokens: 20 },
    { ...emptySummary(), requests: 1, inputTokens: 300, hitTokens: 150, missTokens: 150, estimatedCostUsd: 0.5 },
  );
  assert.equal(combined.requests, 3);
  assert.equal(combined.inputTokens, 400);
  assert.ok(Math.abs(combined.hitRate - 57.5) < 1e-9);
  assert.equal(combined.estimatedCostUsd, 0.5);
});

test("normalizeAgyUsageJson converts remaining fractions and sorts windows", () => {
  const now = 1700000000000;
  const result = normalizeAgyUsageJson({
    status: "SUCCESS",
    command: {
      name: "usage",
      data: {
        groups: [
          {
            name: "Gemini Models",
            buckets: [
              { id: "gemini-weekly", name: "Weekly Limit Remaining", window: "weekly", remaining_fraction: 0.0086, reset_time: "2026-12-20T02:22:36Z" },
              { id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h", remaining_fraction: 0.9388, reset_time: "2026-12-17T14:59:31Z" },
            ],
          },
          {
            name: "Claude and GPT models",
            buckets: [
              { id: "3p-weekly", name: "Weekly Limit Remaining", window: "weekly", remaining_fraction: 1 },
              { id: "3p-5h", name: "Five Hour Limit Remaining", window: "5h", remaining_fraction: 1 },
            ],
          },
        ],
      },
    },
  }, now);

  assert.equal(result.observedAt, new Date(now).toISOString());
  assert.equal(result.groups[0].name, "Gemini");
  assert.deepEqual(result.groups[0].buckets.map((bucket) => bucket.label), ["5 小时", "每周"]);
  assert.ok(Math.abs(result.groups[0].buckets[0].remainingPercent - 93.88) < 0.00001);
  assert.ok(Math.abs(result.groups[0].buckets[0].usedPercent - 6.12) < 0.00001);
  assert.ok(Math.abs(result.groups[0].buckets[1].remainingPercent - 0.86) < 0.00001);
  assert.equal(result.groups[0].buckets[0].resetsAt, "2026-12-17T14:59:31.000Z");
  assert.equal(result.groups[1].name, "Claude / GPT");

  assert.throws(() => normalizeAgyUsageJson({ status: "FAILED" }));
  assert.throws(() => normalizeAgyUsageJson({ status: "SUCCESS", command: { data: { groups: [] } } }));
});

test("normalizeAntigravityManagerQuota converts Manager snapshots", () => {
  const result = normalizeAntigravityManagerQuota({
    last_updated: 1700000000,
    email: "private@example.com",
    quota_groups: [
      {
        display_name: "Gemini Models",
        buckets: [
          {
            bucket_id: "gemini-weekly",
            display_name: "Weekly Limit Remaining",
            window: "weekly",
            remaining_fraction: 0.9894,
            reset_time: "2026-12-25T15:32:07Z",
          },
          {
            bucket_id: "gemini-5h",
            display_name: "Five Hour Limit Remaining",
            window: "5h",
            remaining_fraction: 0.5,
            reset_time: "2026-12-18T20:32:07Z",
          },
        ],
      },
      {
        display_name: "Claude and GPT models",
        buckets: [
          {
            bucket_id: "3p-weekly",
            display_name: "Weekly Limit Remaining",
            window: "weekly",
            remaining_fraction: 1,
            reset_time: "",
          },
        ],
      },
    ],
  });

  assert.equal(result.observedAt, new Date(1700000000 * 1000).toISOString());
  assert.deepEqual(result.groups.map((group) => group.name), ["Gemini", "Claude / GPT"]);
  assert.deepEqual(result.groups[0].buckets.map((bucket) => bucket.id), ["gemini-5h", "gemini-weekly"]);
  assert.deepEqual(result.groups[0].buckets.map((bucket) => bucket.label), ["5 小时", "每周"]);
  assert.equal(result.groups[0].buckets[0].remainingPercent, 50);
  assert.equal(result.groups[0].buckets[0].usedPercent, 50);
  assert.equal(result.groups[0].buckets[0].resetsAt, "2026-12-18T20:32:07.000Z");
  assert.equal(JSON.stringify(result).includes("private@example.com"), false);

  const fallbackTime = normalizeAntigravityManagerQuota({
    quota_groups: [
      {
        display_name: "Gemini Models",
        buckets: [
          {
            bucket_id: "gemini-5h",
            window: "5h",
            remaining_fraction: 1,
            observed_at: 1700000123456,
          },
        ],
      },
    ],
  });
  assert.equal(fallbackTime.observedAt, new Date(1700000123456).toISOString());

  assert.equal(normalizeAntigravityManagerQuota(null), null);
  assert.equal(normalizeAntigravityManagerQuota({ last_updated: 1700000000 }), null);
  assert.equal(normalizeAntigravityManagerQuota({
    quota_groups: [{ display_name: "Gemini Models", buckets: [{ bucket_id: "x", remaining_fraction: 1 }] }],
  }), null);
});

test("normalizeOpenCodexQuotaPool maps Codex windows and DeepSeek balance", () => {
  const now = Date.parse("2026-12-17T13:20:00Z");
  const result = normalizeOpenCodexQuotaPool({
    generatedAt: "2026-12-17T13:19:00Z",
    providers: [
      {
        provider: "openai",
        accounts: [{ plan: "plus", state: "available" }],
        pooled: {
          windows: [
            { id: "weekly", kind: "weekly", label: "Weekly", usedPercent: 50, observedAt: "2026-12-17T13:15:55Z", resetsAt: "2026-12-19T09:28:07Z" },
            { id: "5h", kind: "burst_5h", label: "5-hour", usedPercent: 11, observedAt: "2026-12-17T13:15:55Z", resetsAt: "2026-12-17T14:26:15Z", windowSeconds: 18000 },
          ],
        },
      },
      {
        provider: "deepseek",
        accounts: [],
        pooled: {
          windows: [
            { id: "custom:API balance (¥17.08)", kind: "custom", label: "API balance (¥17.08)", usedPercent: 0, observedAt: "2026-12-17T13:15:55Z" },
          ],
        },
      },
    ],
  }, { now });

  assert.equal(result.codex.status, "ok");
  assert.equal(result.codex.plan, "plus");
  assert.equal(result.codex.observedAt, "2026-12-17T13:15:55.000Z");
  assert.deepEqual(result.codex.windows.map((window) => window.label), ["5 小时", "每周"]);
  assert.equal(result.codex.windows[0].remainingPercent, 89);
  assert.equal(result.codex.windows[1].remainingPercent, 50);
  assert.equal(result.codex.message, null);

  assert.equal(result.deepseek.status, "ok");
  assert.equal(result.deepseek.observedAt, "2026-12-17T13:15:55.000Z");
  assert.equal(result.deepseek.message, null);
  assert.equal(result.deepseek.balances.length, 1);
  assert.equal(result.deepseek.balances[0].kind, "balance");
  assert.equal(result.deepseek.balances[0].label, "API 余额");
  assert.equal(result.deepseek.balances[0].text, "¥17.08");
  assert.equal(result.deepseek.balances[0].usedPercent, null);
});

test("normalizeOpenCodexQuotaPool reports empty pools as unavailable", () => {
  const result = normalizeOpenCodexQuotaPool({ generatedAt: "2026-12-17T13:19:00Z", providers: [] });
  assert.equal(result.codex.status, "unavailable");
  assert.equal(result.deepseek.status, "unavailable");
  assert.match(result.codex.message, /尚未返回/);
});
