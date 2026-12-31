import { isStale } from "./cache.mjs";

const clampPercent = (value) => Math.max(0, Math.min(100, value));

function numberOrNull(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim() !== "") {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function numberOrZero(value) {
  return numberOrNull(value) ?? 0;
}

function toIso(value) {
  if (value === null || value === undefined) return null;
  const ms = typeof value === "number" ? value : Date.parse(String(value));
  if (!Number.isFinite(ms)) return null;
  return new Date(ms).toISOString();
}

function timestampMs(value) {
  if (typeof value === "number" && Number.isFinite(value)) {
    return value < 1e12 ? value * 1000 : value;
  }
  if (typeof value === "string" && value.trim()) {
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

export function canonicalProvider(rawProvider) {
  const raw = String(rawProvider ?? "").trim().toLowerCase();
  if (["claude", "claude code", "anthropic"].includes(raw)) return "claude";
  if (raw === "openai") return "codex";
  if (raw === "deepseek" || raw === "ds4") return "deepseek";
  if (raw === "antigravity" || raw === "agy" || raw === "google-antigravity") {
    return "antigravity";
  }
  return "other";
}

export function providerLabel(provider) {
  switch (provider) {
    case "claude":
      return "Claude Code";
    case "codex":
      return "Codex";
    case "deepseek":
      return "DeepSeek";
    case "antigravity":
      return "反重力";
    default:
      return "其他";
  }
}

export function emptySummary() {
  return {
    requests: 0,
    measuredRequests: 0,
    inputTokens: 0,
    hitTokens: 0,
    missTokens: 0,
    cachedInputTokens: 0,
    cacheCreationInputTokens: 0,
    outputTokens: 0,
    hitRate: null,
    estimatedCostUsd: null,
    pricedRequests: 0,
    unpricedRequests: 0,
  };
}

export function combineSummaries(...items) {
  const out = emptySummary();
  let hasCost = false;
  let cost = 0;
  for (const item of items.filter(Boolean)) {
    out.requests += numberOrZero(item.requests);
    out.measuredRequests += numberOrZero(item.measuredRequests);
    out.inputTokens += numberOrZero(item.inputTokens);
    out.hitTokens += numberOrZero(item.hitTokens);
    out.missTokens += numberOrZero(item.missTokens);
    out.cachedInputTokens += numberOrZero(item.cachedInputTokens);
    out.cacheCreationInputTokens += numberOrZero(item.cacheCreationInputTokens);
    out.outputTokens += numberOrZero(item.outputTokens);
    out.pricedRequests += numberOrZero(item.pricedRequests);
    out.unpricedRequests += numberOrZero(item.unpricedRequests);
    const itemCost = numberOrNull(item.estimatedCostUsd);
    if (itemCost !== null) {
      hasCost = true;
      cost += itemCost;
    }
  }
  out.estimatedCostUsd = hasCost ? cost : null;
  out.hitRate = out.inputTokens > 0 ? (out.hitTokens / out.inputTokens) * 100 : null;
  return out;
}

export function normalizeOpenCodexEntry(entry) {
  if (!entry || typeof entry !== "object") return null;
  const ts = timestampMs(entry.timestamp);
  if (ts === null) return null;

  const usage = entry.usage && typeof entry.usage === "object" ? entry.usage : {};
  const inputTokens = numberOrNull(usage.inputTokens);
  const cachedRaw =
    usage.cachedInputTokens ??
    usage.cacheReadInputTokens ??
    usage.prompt_cache_hit_tokens ??
    null;
  let hitTokens = numberOrNull(cachedRaw);
  const explicitMiss = numberOrNull(usage.prompt_cache_miss_tokens);
  let missTokens = explicitMiss;

  if (hitTokens === null && missTokens !== null && inputTokens !== null) {
    hitTokens = Math.max(0, inputTokens - missTokens);
  }
  if (missTokens === null && hitTokens !== null && inputTokens !== null) {
    missTokens = Math.max(0, inputTokens - hitTokens);
  }

  const rawProvider = entry.provider || "unknown";
  const provider = canonicalProvider(rawProvider);

  return {
    source: "opencodex",
    upstreamProvider: rawProvider,
    provider,
    model: entry.resolvedModel || entry.model || "-",
    ts,
    statusCode: numberOrNull(entry.status),
    durationMs: numberOrNull(entry.durationMs),
    firstOutputMs: numberOrNull(entry.firstOutputMs),
    inputTokens,
    hitTokens,
    missTokens,
    cacheCreationTokens: numberOrNull(usage.cacheCreationInputTokens),
    outputTokens: numberOrNull(usage.outputTokens),
    reasoningTokens: numberOrNull(usage.reasoningOutputTokens),
    estimatedCostUsd: null,
  };
}

function providerRowToSummary(row) {
  const requests = numberOrZero(row.requests);
  const measuredRequests = numberOrZero(row.measuredRequests);
  const inputTokens = numberOrZero(row.inputTokens);
  const hitTokens = numberOrZero(row.cachedInputTokens ?? row.cacheReadInputTokens);
  const cacheCreationInputTokens = numberOrZero(row.cacheCreationInputTokens);
  const outputTokens = numberOrZero(row.outputTokens);
  const cost = numberOrNull(row.estimatedCostUsd);
  const pricedRequests = numberOrZero(row.pricedRequests);
  const unpricedRequests = numberOrZero(row.unpricedRequests);
  const missTokens = Math.max(0, inputTokens - hitTokens);
  return {
    requests,
    measuredRequests,
    inputTokens,
    hitTokens,
    missTokens,
    cachedInputTokens: hitTokens,
    cacheCreationInputTokens,
    outputTokens,
    hitRate: inputTokens > 0 ? (hitTokens / inputTokens) * 100 : null,
    estimatedCostUsd: cost,
    pricedRequests,
    unpricedRequests,
  };
}

function modelRowToView(row) {
  const summary = providerRowToSummary(row);
  return {
    provider: canonicalProvider(row.provider),
    rawProvider: row.provider || "unknown",
    model: row.model || "-",
    requests: summary.requests,
    measuredRequests: summary.measuredRequests,
    inputTokens: summary.inputTokens,
    hitTokens: summary.hitTokens,
    missTokens: summary.missTokens,
    outputTokens: summary.outputTokens,
    hitRate: summary.hitRate,
    estimatedCostUsd: summary.estimatedCostUsd,
    unpricedRequests: summary.unpricedRequests,
  };
}

export function normalizeOpenCodexUsageResponse(data, providerFilter = "all") {
  const rawProviders = Array.isArray(data?.providers) ? data.providers : [];
  const grouped = new Map();
  for (const row of rawProviders) {
    const key = canonicalProvider(row.provider);
    const previous = grouped.get(key);
    const next = providerRowToSummary(row);
    grouped.set(key, previous ? combineSummaries(previous, next) : next);
  }

  const allModels = (Array.isArray(data?.models) ? data.models : []).map(modelRowToView);
  const providerViews = [...grouped.entries()]
    .map(([provider, summary]) => ({ provider, ...summary }))
    .sort((a, b) => b.requests - a.requests);

  let summary;
  let models;
  let providers;
  if (providerFilter === "antigravity") {
    summary = emptySummary();
    models = [];
    providers = [];
  } else if (providerFilter === "all") {
    summary = combineSummaries(...grouped.values());
    models = allModels;
    providers = providerViews;
  } else {
    summary = grouped.get(providerFilter) || emptySummary();
    models = allModels.filter((row) => row.provider === providerFilter);
    providers = providerViews.filter((row) => row.provider === providerFilter);
  }

  models.sort((a, b) => {
    if (b.requests !== a.requests) return b.requests - a.requests;
    return a.model.localeCompare(b.model);
  });

  return {
    summary,
    models,
    providers,
    complete: data?.historyTruncated !== true && data?.entriesTruncated !== true,
    historyTruncated: data?.historyTruncated === true,
    entriesTruncated: data?.entriesTruncated === true,
    generatedAt: toIso(data?.generatedAt),
    snapshotWindowStart: toIso(data?.snapshotWindowStart),
    snapshotWindowEnd: toIso(data?.snapshotWindowEnd),
  };
}

export function makeAntigravitySummary(row) {
  const requests = numberOrZero(row?.requests);
  const measuredRequests = numberOrZero(row?.measured_requests);
  const uncached = numberOrZero(row?.uncached_input);
  const cached = numberOrZero(row?.cached_input);
  const cacheWrite = numberOrZero(row?.cache_write);
  const output = numberOrZero(row?.output_tokens);
  const totalInput = uncached + cached + cacheWrite;
  const cost = numberOrNull(row?.cost);
  return {
    requests,
    measuredRequests,
    inputTokens: totalInput,
    hitTokens: cached,
    missTokens: uncached + cacheWrite,
    cachedInputTokens: cached,
    cacheCreationInputTokens: cacheWrite,
    outputTokens: output,
    hitRate: totalInput > 0 ? (cached / totalInput) * 100 : null,
    estimatedCostUsd: cost,
    pricedRequests: numberOrZero(row?.priced),
    unpricedRequests: numberOrZero(row?.unpriced),
  };
}

export function makeAntigravityModelRow(row) {
  const summary = makeAntigravitySummary(row);
  return {
    provider: "antigravity",
    rawProvider: "agy",
    model: row?.model || row?.request_model || "-",
    requests: summary.requests,
    measuredRequests: summary.measuredRequests,
    inputTokens: summary.inputTokens,
    hitTokens: summary.hitTokens,
    missTokens: summary.missTokens,
    outputTokens: summary.outputTokens,
    hitRate: summary.hitRate,
    estimatedCostUsd: summary.estimatedCostUsd,
    unpricedRequests: summary.unpricedRequests,
  };
}

function agyGroupName(name) {
  if (/^Gemini Models$/i.test(name)) return "Gemini";
  if (/^Claude and GPT models$/i.test(name)) return "Claude / GPT";
  return name || "反重力";
}

function agyBucketLabel(bucket) {
  const id = String(bucket.id || "").toLowerCase();
  const window = String(bucket.window || "").toLowerCase();
  if (window === "weekly" || id.includes("weekly")) return "每周";
  if (window === "5h" || id.includes("5h") || /five/i.test(bucket.name || "")) return "5 小时";
  if (window === "daily" || id.includes("daily")) return "每天";
  return bucket.name || id || "额度";
}

function windowOrder(window, id) {
  const text = String(window || "").toLowerCase();
  const key = String(id || "").toLowerCase();
  if (text === "5h" || key.includes("5h") || key.includes("five")) return 0;
  if (text === "daily" || key.includes("daily")) return 1;
  if (text === "weekly" || key.includes("weekly")) return 2;
  if (text === "monthly" || key.includes("monthly")) return 3;
  return 9;
}

function normalizeAgyGroups(rawGroups) {
  return (Array.isArray(rawGroups) ? rawGroups : [])
    .map((group) => {
      const rawGroupName = group?.name ?? group?.display_name ?? "";
      const buckets = (Array.isArray(group?.buckets) ? group.buckets : [])
        .map((bucket) => {
          const fraction = numberOrNull(bucket?.remaining_fraction);
          if (fraction === null) return null;
          const id = bucket?.id ?? bucket?.bucket_id ?? "";
          const rawName = bucket?.name ?? bucket?.display_name ?? "";
          const window = bucket?.window ?? "";
          const remainingPercent = clampPercent(fraction * 100);
          const usedPercent = clampPercent(100 - remainingPercent);
          return {
            id,
            label: agyBucketLabel({ id, window, name: rawName }),
            window,
            order: windowOrder(window, id),
            remainingPercent,
            usedPercent,
            resetsAt: toIso(bucket?.reset_time),
            rawName,
            description: bucket?.description || "",
          };
        })
        .filter(Boolean)
        .sort((a, b) => a.order - b.order)
        .map(({ order, ...bucket }) => bucket);
      return {
        name: agyGroupName(rawGroupName),
        rawName: rawGroupName,
        description: group?.description || "",
        buckets,
      };
    })
    .filter((group) => group.buckets.length > 0);
}

export function normalizeAgyUsageJson(raw, now = Date.now()) {
  if (!raw || typeof raw !== "object") {
    throw new Error("agy 未返回有效 JSON");
  }
  if (raw.status && String(raw.status).toUpperCase() !== "SUCCESS") {
    throw new Error("agy 未返回成功状态");
  }
  const rawGroups = raw?.command?.data?.groups;
  if (!Array.isArray(rawGroups)) {
    throw new Error("agy 返回结构缺少额度分组");
  }

  const groups = normalizeAgyGroups(rawGroups);

  if (groups.length === 0) {
    throw new Error("agy 没有返回可用额度窗口");
  }

  return { observedAt: toIso(now), groups };
}

export function normalizeAntigravityManagerQuota(quota) {
  if (!quota || typeof quota !== "object") return null;
  const groups = normalizeAgyGroups(quota.quota_groups);
  if (groups.length === 0) return null;

  let observedMs = timestampMs(quota.last_updated);
  if (observedMs === null) {
    const bucketTimes = (Array.isArray(quota.quota_groups) ? quota.quota_groups : [])
      .flatMap((group) => (Array.isArray(group?.buckets) ? group.buckets : []))
      .map((bucket) => timestampMs(bucket?.observed_at))
      .filter((value) => value !== null);
    if (bucketTimes.length > 0) observedMs = Math.max(...bucketTimes);
  }
  if (observedMs === null) return null;

  return {
    observedAt: new Date(observedMs).toISOString(),
    groups,
  };
}

function quotaWindowLabel(window) {
  const kind = String(window?.kind || "").toLowerCase();
  const id = String(window?.id || "").toLowerCase();
  if (kind === "burst_5h" || id === "5h") return "5 小时";
  if (kind === "weekly" || id === "weekly") return "每周";
  if (kind === "monthly" || id === "monthly") return "每月";
  if (kind === "daily" || id === "daily") return "每天";
  return window?.label || window?.id || "额度";
}

function normalizePercentageWindow(window, fallbackObservedAt, now) {
  const usedRaw = numberOrNull(window?.usedPercent);
  const usedPercent = usedRaw === null ? null : clampPercent(usedRaw);
  const remainingPercent = usedPercent === null ? null : clampPercent(100 - usedPercent);
  const observedAt = toIso(window?.observedAt) || toIso(fallbackObservedAt);
  return {
    id: window?.id || "",
    kind: window?.kind || "custom",
    label: quotaWindowLabel(window),
    rawLabel: window?.label || null,
    order: windowOrder(window?.window, window?.id),
    usedPercent,
    remainingPercent,
    resetsAt: toIso(window?.resetsAt),
    windowSeconds: numberOrNull(window?.windowSeconds),
    observedAt,
    exhausted: window?.exhausted === true,
  };
}

function normalizeBalanceWindow(window, fallbackObservedAt) {
  const rawLabel = String(window?.label || window?.id || "API balance");
  const match = rawLabel.match(/^API balance\s*\((.+)\)$/i);
  return {
    id: window?.id || "balance",
    kind: "balance",
    label: "API 余额",
    text: match ? match[1] : rawLabel,
    rawLabel,
    usedPercent: null,
    remainingPercent: null,
    observedAt: toIso(window?.observedAt) || toIso(fallbackObservedAt),
  };
}

function latestIso(...values) {
  let latest = null;
  let latestMs = -Infinity;
  for (const value of values) {
    const iso = toIso(value);
    const ms = iso ? Date.parse(iso) : NaN;
    if (Number.isFinite(ms) && ms > latestMs) {
      latestMs = ms;
      latest = iso;
    }
  }
  return latest;
}

export function normalizeOpenCodexQuotaPool(pool, { now = Date.now() } = {}) {
  const generatedAt = toIso(pool?.generatedAt);
  const providers = Array.isArray(pool?.providers) ? pool.providers : [];

  const openai = providers.find((item) => item?.provider === "openai");
  const codexAccount = Array.isArray(openai?.accounts) ? openai.accounts[0] : null;
  const codexRawWindows = Array.isArray(openai?.pooled?.windows) && openai.pooled.windows.length
    ? openai.pooled.windows
    : Array.isArray(codexAccount?.windows)
      ? codexAccount.windows
      : [];
  const codexWindows = codexRawWindows
    .map((window) => normalizePercentageWindow(window, generatedAt, now))
    .filter((window) => window.remainingPercent !== null)
    .sort((a, b) => a.order - b.order)
    .map(({ order, ...window }) => window);
  const codexObservedAt =
    latestIso(...codexWindows.map((window) => window.observedAt)) || generatedAt;
  const codex = {
    status: codexWindows.length ? "ok" : "unavailable",
    observedAt: codexObservedAt,
    stale: codexWindows.length ? isStale(codexObservedAt, now, 30 * 60 * 1000) : false,
    plan: typeof codexAccount?.plan === "string" ? codexAccount.plan : null,
    accountState: typeof codexAccount?.state === "string" ? codexAccount.state : null,
    windows: codexWindows,
    message: codexWindows.length ? null : "OpenCodex 尚未返回 Codex 额度",
  };

  const deepseek = providers.find((item) => item?.provider === "deepseek");
  const deepseekRawWindows = Array.isArray(deepseek?.pooled?.windows)
    ? deepseek.pooled.windows
    : [];
  const balances = deepseekRawWindows
    .filter((window) => /balance/i.test(String(window?.label || window?.id || "")))
    .map((window) => normalizeBalanceWindow(window, generatedAt));
  const deepseekObservedAt =
    latestIso(...balances.map((balance) => balance.observedAt)) || generatedAt;
  const deepseekQuota = {
    status: balances.length ? "ok" : "unavailable",
    observedAt: deepseekObservedAt,
    stale: balances.length ? isStale(deepseekObservedAt, now, 30 * 60 * 1000) : false,
    balances,
    message: balances.length ? null : "OpenCodex 尚未返回 DeepSeek 余额",
  };

  return { codex, deepseek: deepseekQuota };
}

export function toIsoString(value) {
  return toIso(value);
}
