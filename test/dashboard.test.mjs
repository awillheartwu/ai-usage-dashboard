import test from "node:test";
import assert from "node:assert/strict";
import { DashboardService } from "../src/dashboard.mjs";

function makeService({ quotaOk = true, quotaError = null, opencodexOk = true } = {}) {
  let invalidated = 0;
  let refreshed = 0;
  let opencodexRefreshed = 0;
  const snapshot = {
    status: quotaOk ? "ok" : "stale",
    observedAt: "2026-12-17T14:00:00.000Z",
    stale: !quotaOk,
    refreshing: false,
    groups: [{ name: "Gemini", buckets: [] }],
    message: quotaError,
  };
  const service = new DashboardService({
    config: {},
    opencodex: {
      invalidateCaches() {
        invalidated += 1;
      },
      async refreshQuotaPool() {
        opencodexRefreshed += 1;
        if (!opencodexOk) throw new Error("OpenCodex quota refresh failed");
        return {
          codexOk: true,
          deepseekOk: true,
          poolView: { codex: { status: "ok" }, deepseek: { status: "ok" } },
        };
      },
    },
    antigravityUsage: {},
    antigravityQuota: {
      async refresh() {
        refreshed += 1;
        return { ok: quotaOk, error: quotaError, snapshot };
      },
      getSnapshot() {
        return snapshot;
      },
    },
  });
  return {
    service,
    counts: () => ({ invalidated, refreshed, opencodexRefreshed }),
  };
}

test("DashboardService.refresh invalidates caches and reports success", async () => {
  const { service, counts } = makeService();
  const result = await service.refresh();
  assert.deepEqual(counts(), { invalidated: 1, refreshed: 1, opencodexRefreshed: 1 });
  assert.equal(result.ok, true);
  assert.equal(result.message, "额度与数据已刷新");
  assert.equal(result.antigravityQuota.status, "ok");
  assert.deepEqual(
    Object.fromEntries(Object.entries(result.services).map(([key, value]) => [key, value.ok])),
    { codex: true, deepseek: true, antigravity: true },
  );
  assert.ok(Number.isFinite(Date.parse(result.refreshedAt)));
});

test("DashboardService.refresh preserves the previous snapshot on quota failure", async () => {
  const { service, counts } = makeService({
    quotaOk: false,
    quotaError: "agy 额度查询超时",
  });
  const result = await service.refresh();
  assert.deepEqual(counts(), { invalidated: 1, refreshed: 1, opencodexRefreshed: 1 });
  assert.equal(result.ok, false);
  assert.match(result.message, /反重力/);
  assert.equal(result.antigravityQuota.status, "stale");
  assert.equal(result.services.codex.ok, true);
  assert.equal(result.services.deepseek.ok, true);
  assert.equal(result.services.antigravity.ok, false);
  assert.match(result.services.antigravity.error, /agy 额度查询超时/);
});

test("DashboardService.refresh reports Codex and DeepSeek failures independently", async () => {
  const { service } = makeService({ opencodexOk: false });
  const result = await service.refresh();
  assert.equal(result.ok, false);
  assert.match(result.message, /Codex/);
  assert.match(result.message, /DeepSeek/);
  assert.equal(result.message.includes("反重力"), false);
  assert.equal(result.services.codex.ok, false);
  assert.equal(result.services.deepseek.ok, false);
  assert.equal(result.services.antigravity.ok, true);
});

test("DashboardService.refresh deduplicates concurrent refresh requests", async () => {
  const { service, counts } = makeService();
  const [first, second] = await Promise.all([service.refresh(), service.refresh()]);
  assert.equal(first, second);
  assert.deepEqual(counts(), { invalidated: 1, refreshed: 1, opencodexRefreshed: 1 });
});
