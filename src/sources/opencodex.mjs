import fs from "node:fs";
import path from "node:path";
import { createTtlCache, toMs } from "../cache.mjs";
import {
  canonicalProvider,
  combineSummaries,
  emptySummary,
  normalizeOpenCodexEntry,
  normalizeOpenCodexQuotaPool,
  normalizeOpenCodexUsageResponse,
} from "../normalize.mjs";
import { IncrementalJsonlStore } from "./incremental-jsonl.mjs";

function isoFromMs(value) {
  return Number.isFinite(value) ? new Date(value).toISOString() : null;
}

function friendlyApiError(error) {
  if (error?.name === "AbortError" || /timeout|timed out/i.test(String(error?.message))) {
    return "OpenCodex 本地接口超时";
  }
  if (/ENOENT|no such file/i.test(String(error?.message))) {
    return "OpenCodex 本地接口未启动";
  }
  return "OpenCodex 本地接口不可用";
}

function addEntryToMaps(entry, summaryAccumulator, modelMap, providerMap) {
  const providerKey = entry.provider;
  const modelKey = `${providerKey}\0${entry.model}`;
  const input = entry.inputTokens ?? 0;
  const hit = entry.hitTokens ?? 0;
  const miss = entry.missTokens ?? (entry.inputTokens === null ? 0 : Math.max(0, input - hit));
  const cacheWrite = entry.cacheCreationTokens ?? 0;
  const output = entry.outputTokens ?? 0;
  summaryAccumulator.requests += 1;
  if (entry.inputTokens !== null) summaryAccumulator.measuredRequests += 1;
  summaryAccumulator.inputTokens += input;
  summaryAccumulator.hitTokens += hit;
  summaryAccumulator.missTokens += miss;
  summaryAccumulator.cachedInputTokens += hit;
  summaryAccumulator.cacheCreationInputTokens += cacheWrite;
  summaryAccumulator.outputTokens += output;
  summaryAccumulator.unpricedRequests += 1;

  const updateRow = (row) => {
    row.requests += 1;
    if (entry.inputTokens !== null) row.measuredRequests += 1;
    row.inputTokens += input;
    row.hitTokens += hit;
    row.missTokens += miss;
    row.outputTokens += output;
    row.unpricedRequests += 1;
  };

  if (!modelMap.has(modelKey)) {
    modelMap.set(modelKey, {
      provider: providerKey,
      rawProvider: entry.upstreamProvider,
      model: entry.model,
      requests: 0,
      measuredRequests: 0,
      inputTokens: 0,
      hitTokens: 0,
      missTokens: 0,
      outputTokens: 0,
      hitRate: null,
      estimatedCostUsd: null,
      unpricedRequests: 0,
    });
  }
  updateRow(modelMap.get(modelKey));

  if (!providerMap.has(providerKey)) {
    providerMap.set(providerKey, emptySummary());
  }
  updateRow(providerMap.get(providerKey));
}

export class OpenCodexSource {
  constructor(config) {
    this.config = config;
    this.usageStore = new IncrementalJsonlStore(
      config.opencodexUsageFile,
      normalizeOpenCodexEntry,
    );
    this.usageCache = createTtlCache({ ttlMs: 4000 });
    this.quotaCache = createTtlCache({ ttlMs: 4000 });
  }

  warm() {
    setImmediate(() => {
      try {
        this.usageStore.refresh();
      } catch {
        /* startup warming is best effort */
      }
    });
  }

  resolveBaseUrl() {
    if (this.config.opencodexUrl) return this.config.opencodexUrl;
    try {
      const runtime = JSON.parse(
        fs.readFileSync(this.config.opencodexRuntimePortFile, "utf8"),
      );
      const port = Number(runtime?.port);
      if (Number.isInteger(port) && port > 0 && port < 65536) {
        return `http://127.0.0.1:${port}`;
      }
    } catch {
      /* fall through */
    }
    try {
      const config = JSON.parse(fs.readFileSync(this.config.opencodexConfigFile, "utf8"));
      const port = Number(config?.port);
      if (Number.isInteger(port) && port > 0 && port < 65536) {
        return `http://127.0.0.1:${port}`;
      }
    } catch {
      /* fall through */
    }
    return "http://127.0.0.1:10100";
  }

  readAdminToken() {
    try {
      const token = fs.readFileSync(this.config.opencodexAdminTokenFile, "utf8").trim();
      if (!token) throw new Error("empty token");
      return token;
    } catch {
      throw new Error("OpenCodex 管理令牌不可用");
    }
  }

  async apiGet(pathname) {
    const baseUrl = this.resolveBaseUrl();
    const token = this.readAdminToken();
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), this.config.openCodexApiTimeoutMs);
    try {
      const response = await fetch(`${baseUrl}${pathname}`, {
        method: "GET",
        headers: {
          Authorization: `Bearer ${token}`,
          Accept: "application/json",
        },
        signal: controller.signal,
      });
      if (!response.ok) {
        throw new Error(`OpenCodex API ${response.status}`);
      }
      return await response.json();
    } catch (error) {
      const friendly = new Error(friendlyApiError(error));
      friendly.cause = error;
      throw friendly;
    } finally {
      clearTimeout(timeout);
    }
  }

  async getUsageData(rangeDef, now = Date.now()) {
    const cached = this.usageCache.get(rangeDef.key);
    if (cached) return cached;

    const params = new URLSearchParams();
    if (rangeDef.spanMs) {
      params.set("since", String(now - rangeDef.spanMs));
      params.set("until", String(now));
    } else {
      params.set("range", "all");
    }
    const data = await this.apiGet(`/api/usage?${params.toString()}`);
    const result = { data, fetchedAt: now };
    this.usageCache.set(rangeDef.key, result);
    return result;
  }

  buildFallbackUsage(rangeDef, providerFilter, now) {
    if (providerFilter === "antigravity") {
      return {
        summary: emptySummary(),
        models: [],
        providers: [],
        complete: true,
        historyTruncated: false,
        entriesTruncated: false,
        generatedAt: isoFromMs(now),
        snapshotWindowStart: null,
        snapshotWindowEnd: isoFromMs(now),
      };
    }
    this.usageStore.refresh();
    const since = rangeDef.spanMs ? now - rangeDef.spanMs : null;
    const entries = this.usageStore.entries.filter((entry) => {
      if (since !== null && entry.ts < since) return false;
      if (providerFilter !== "all" && entry.provider !== providerFilter) return false;
      return true;
    });

    const summaryAccumulator = {
      ...emptySummary(),
      estimatedCostUsd: null,
    };
    const modelMap = new Map();
    const providerMap = new Map();
    for (const entry of entries) {
      addEntryToMaps(entry, summaryAccumulator, modelMap, providerMap);
    }
    const finalizeSummary = (row) => {
      row.hitRate = row.inputTokens > 0 ? (row.hitTokens / row.inputTokens) * 100 : null;
      return row;
    };
    const models = [...modelMap.values()].map(finalizeSummary).sort((a, b) => {
      if (b.requests !== a.requests) return b.requests - a.requests;
      return a.model.localeCompare(b.model);
    });
    const providers = [...providerMap.entries()]
      .map(([provider, summary]) => ({ provider, ...finalizeSummary(summary) }))
      .sort((a, b) => b.requests - a.requests);
    return {
      summary: finalizeSummary(summaryAccumulator),
      models,
      providers,
      complete: true,
      historyTruncated: false,
      entriesTruncated: false,
      generatedAt: isoFromMs(now),
      snapshotWindowStart: null,
      snapshotWindowEnd: isoFromMs(now),
    };
  }

  async getUsageView(rangeDef, providerFilter, now = Date.now()) {
    try {
      const { data, fetchedAt } = await this.getUsageData(rangeDef, now);
      const view = normalizeOpenCodexUsageResponse(data, providerFilter);
      const complete = view.complete;
      return {
        view,
        status: complete ? "ok" : "degraded",
        updatedAt: view.generatedAt || isoFromMs(fetchedAt),
        message: complete ? null : "OpenCodex 返回的历史数据不完整",
        fallback: false,
      };
    } catch (error) {
      const view = this.buildFallbackUsage(rangeDef, providerFilter, now);
      return {
        view,
        status: "degraded",
        updatedAt: isoFromMs(now),
        message: "OpenCodex 接口不可用，已降级为本地日志汇总，费用估算暂不可用",
        fallback: true,
        error: error?.message || "OpenCodex 接口不可用",
      };
    }
  }

  async getQuotaPoolView(now = Date.now(), { force = false } = {}) {
    if (!force) {
      const cached = this.quotaCache.get("quota-pool");
      if (cached) return cached;
    }
    try {
      const pool = await this.apiGet("/api/quota-pool");
      const view = normalizeOpenCodexQuotaPool(pool, { now });
      this.quotaCache.set("quota-pool", view);
      return view;
    } catch (error) {
      return {
        codex: {
          status: "unavailable",
          observedAt: null,
          stale: false,
          plan: null,
          accountState: null,
          windows: [],
          message: "OpenCodex 额度池暂不可用",
        },
        deepseek: {
          status: "unavailable",
          observedAt: null,
          stale: false,
          balances: [],
          message: "OpenCodex 额度池暂不可用",
        },
        error: error?.message || "OpenCodex 额度池暂不可用",
      };
    }
  }

  async refreshQuotaPool() {
    const quotaData = await this.apiGet("/api/provider-quotas?refresh=1");
    const completedAt = Date.now();
    const poolView = await this.getQuotaPoolView(completedAt, { force: true });
    const reports = Array.isArray(quotaData?.reports) ? quotaData.reports : [];
    const hasFreshReport = (providerName) => {
      const report = reports.find((item) => item?.provider === providerName);
      if (!report || !report.quota) return false;
      if (report.unavailable === true || report.failure) return false;
      const updatedAt = Number(report.updatedAt ?? report.quota.updatedAt);
      return Number.isFinite(updatedAt) && completedAt - updatedAt < 2 * 60 * 1000;
    };
    const codexOk = poolView.codex?.status === "ok" && hasFreshReport("openai");
    const deepseekOk = poolView.deepseek?.status === "ok" && hasFreshReport("deepseek");
    return {
      poolView,
      codexOk,
      deepseekOk,
      error: null,
    };
  }

  queryLogs({ rangeDef, providerFilter, now, limit, offset = 0 }) {
    if (providerFilter === "antigravity") {
      return { total: 0, entries: [] };
    }
    this.usageStore.refresh();
    const since = rangeDef.spanMs ? now - rangeDef.spanMs : null;
    const filtered = this.usageStore.entries.filter((entry) => {
      if (since !== null && entry.ts < since) return false;
      if (providerFilter !== "all" && entry.provider !== providerFilter) return false;
      return true;
    });
    filtered.sort((a, b) => b.ts - a.ts);
    const total = filtered.length;
    return {
      total,
      entries: filtered.slice(offset, offset + limit),
    };
  }

  getLogStatus() {
    try {
      this.usageStore.refresh();
      const latest = this.usageStore.entries.reduce(
        (max, entry) => (entry.ts > max ? entry.ts : max),
        0,
      );
      return {
        status: "ok",
        exists: this.usageStore.exists,
        entries: this.usageStore.entries.length,
        malformedLines: this.usageStore.badLines,
        updatedAt: latest ? isoFromMs(latest) : null,
        complete: true,
        message: null,
      };
    } catch {
      return {
        status: "unavailable",
        exists: false,
        entries: 0,
        malformedLines: 0,
        updatedAt: null,
        complete: false,
        message: "OpenCodex 日志不可用",
      };
    }
  }

  close() {
    this.usageCache.clear();
    this.quotaCache.clear();
  }

  invalidateCaches() {
    this.usageCache.clear();
    this.quotaCache.clear();
  }
}
