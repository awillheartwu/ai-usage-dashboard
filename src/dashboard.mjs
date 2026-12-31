import { parseProviderFilter, parseRange, rangeWindow } from "./config.mjs";
import { combineSummaries, emptySummary } from "./normalize.mjs";

function isoFromMs(value) {
  return Number.isFinite(value) ? new Date(value).toISOString() : null;
}

function emptyUsageView() {
  return {
    summary: emptySummary(),
    models: [],
    providers: [],
    complete: true,
    historyTruncated: false,
    entriesTruncated: false,
    generatedAt: null,
    snapshotWindowStart: null,
    snapshotWindowEnd: null,
  };
}

function mergeModels(...groups) {
  return groups
    .flat()
    .sort((a, b) => {
      if (b.requests !== a.requests) return b.requests - a.requests;
      const providerCompare = String(a.provider).localeCompare(String(b.provider));
      if (providerCompare !== 0) return providerCompare;
      return String(a.model).localeCompare(String(b.model));
    });
}

function mergeProviders(...groups) {
  const map = new Map();
  for (const row of groups.flat().filter(Boolean)) {
    const key = row.provider;
    if (!key) continue;
    const prev = map.get(key);
    map.set(key, prev ? { provider: key, ...combineSummaries(prev, row) } : { provider: key, ...combineSummaries(row) });
  }
  return [...map.values()].sort((a, b) => b.requests - a.requests);
}

function sourceStatusLabel(status) {
  if (status === "ok") return "ok";
  if (status === "degraded" || status === "stale") return "degraded";
  if (status === "refreshing" || status === "loading") return "loading";
  return "unavailable";
}

function managerSourceEntry(snapshot) {
  return {
    id: "antigravity-manager",
    label: "Antigravity Manager 额度",
    status: sourceStatusLabel(snapshot?.status || "unavailable"),
    updatedAt: snapshot?.observedAt || null,
    complete: snapshot?.hasData === true,
    message: snapshot?.message || null,
  };
}

export class DashboardService {
  constructor({
    config,
    opencodex,
    antigravityUsage,
    antigravityQuota,
    antigravityAccounts = null,
    antigravityManager = null,
    geminiWebQuota = null,
    claudeUsage = null,
    claudeQuota = null,
  }) {
    this.config = config;
    this.claudeUsage = claudeUsage;
    this.claudeQuota = claudeQuota;
    this.opencodex = opencodex;
    this.antigravityUsage = antigravityUsage;
    this.antigravityQuota = antigravityQuota;
    this.antigravityAccounts = antigravityAccounts;
    this.antigravityManager = antigravityManager;
    this.geminiWebQuota = geminiWebQuota;
    this.refreshInFlight = null;
  }

  #claudeSources(quota) {
    const sources = [];
    const usage = this.claudeUsage?.getStatus();
    if (usage?.present || this.claudeUsage?.hasData()) {
      sources.push({ id: "claude-usage", label: "Claude Code 会话", status: usage.status,
        complete: usage.status === "ok", updatedAt: usage.updatedAt, message: usage.message });
    }
    if (quota?.configured) {
      sources.push({ id: "claude-quota", label: "Claude Code 额度", status: sourceStatusLabel(quota.status),
        complete: Boolean(quota.observedAt), updatedAt: quota.observedAt, message: quota.message });
    }
    return sources;
  }

  getAccountIds() {
    return this.antigravityAccounts?.accountIds?.() || [];
  }

  #geminiWebEnabled() {
    return Boolean(this.geminiWebQuota?.hasConfiguredAccounts);
  }

  #accountFilter(providerFilter, account) {
    if (providerFilter !== "antigravity") return "all";
    if (!account || account === "all") return "all";
    return this.getAccountIds().includes(account) ? account : "all";
  }

  async getDashboard({
    range = "1h",
    provider = "all",
    account = "all",
    now = Date.now(),
  } = {}) {
    const rangeDef = parseRange(range) || parseRange("1h");
    const providerFilter = parseProviderFilter(provider) || "all";
    const accountFilter = this.#accountFilter(providerFilter, account);
    const window = rangeWindow(rangeDef, now);

    const opencodexUsagePromise =
      providerFilter === "antigravity"
        ? Promise.resolve({
            view: emptyUsageView(),
            status: "ok",
            updatedAt: isoFromMs(now),
            message: null,
            fallback: false,
          })
        : this.opencodex.getUsageView(rangeDef, providerFilter, now);

    const [
      opencodexUsage,
      quotaPool,
      agySummaryResult,
      agyModelsResult,
      agyLogStatus,
      agyQuota,
      geminiWebQuotaView,
    ] = await Promise.all([
      opencodexUsagePromise,
      this.opencodex.getQuotaPoolView(now),
      Promise.resolve(
        this.antigravityUsage.getSummary(window, providerFilter, accountFilter, now),
      ),
      Promise.resolve(
        this.antigravityUsage.getModels(window, providerFilter, accountFilter, now),
      ),
      Promise.resolve(this.antigravityUsage.getStatus()),
      Promise.resolve(this.antigravityQuota.getSnapshot({ now, triggerRefresh: true })),
      Promise.resolve(
        this.#geminiWebEnabled()
          ? this.geminiWebQuota.getSnapshot({ now, triggerRefresh: true })
          : null,
      ),
    ]);
    const managerSnapshot = this.antigravityManager?.getSnapshot?.({ now }) || null;

    const openView = opencodexUsage.view;
    const agySummary = agySummaryResult.summary || emptySummary();
    const agyModels = agyModelsResult.models || [];
    const claudeQuotaView = this.claudeQuota?.getSnapshot({ now });
    let openEntriesForDedupe = null;
    if (this.claudeUsage && providerFilter !== "antigravity" && this.claudeUsage.hasData?.()) {
      try {
        openEntriesForDedupe = this.opencodex.queryLogs?.({
          rangeDef,
          providerFilter,
          now,
          limit: 100000,
          offset: 0,
        })?.entries || null;
      } catch {
        openEntriesForDedupe = null;
      }
    }
    const claudeView = this.claudeUsage?.getUsageView
      ? this.claudeUsage.getUsageView(window, providerFilter, now, { excludeEntries: openEntriesForDedupe })
      : {
          summary: this.claudeUsage?.getSummary(window, providerFilter, now)?.summary,
          models: this.claudeUsage?.getModels(window, providerFilter, now)?.models || [],
          providers: [],
        };
    const summary = combineSummaries(openView.summary, agySummary, claudeView?.summary);
    const models = mergeModels(openView.models || [], agyModels, claudeView?.models || []);
    const providers = mergeProviders(openView.providers || [], claudeView?.providers || []);

    const quotaApiHasError = Boolean(quotaPool.error);
    const opencodexSourceStatus =
      opencodexUsage.status === "ok" && !quotaApiHasError ? "ok" : "degraded";
    const opencodexUpdatedAt =
      opencodexUsage.updatedAt ||
      quotaPool.codex?.observedAt ||
      quotaPool.deepseek?.observedAt ||
      null;
    const opencodexMessage =
      opencodexUsage.message ||
      (quotaApiHasError ? quotaPool.error : null);

    const agyError = agySummaryResult.error || agyModelsResult.error || null;
    const agyUsageSourceStatus =
      agyLogStatus.status === "ok" && !agyError ? "ok" : "unavailable";

    const codexQuota = {
      provider: "codex",
      status: quotaPool.codex?.status || "unavailable",
      observedAt: quotaPool.codex?.observedAt || null,
      stale: Boolean(quotaPool.codex?.stale),
      plan: quotaPool.codex?.plan || null,
      accountState: quotaPool.codex?.accountState || null,
      windows: quotaPool.codex?.windows || [],
      message: quotaPool.codex?.status === "ok"
        ? (quotaPool.codex?.message || null)
        : (quotaPool.codex?.message || "OpenCodex 尚未返回 Codex 额度"),
    };

    const deepseekQuota = {
      provider: "deepseek",
      status: quotaPool.deepseek?.status || "unavailable",
      observedAt: quotaPool.deepseek?.observedAt || null,
      stale: Boolean(quotaPool.deepseek?.stale),
      balances: quotaPool.deepseek?.balances || [],
      message: quotaPool.deepseek?.status === "ok"
        ? (quotaPool.deepseek?.message || null)
        : (quotaPool.deepseek?.message || "OpenCodex 尚未返回 DeepSeek 余额"),
    };

    const antigravityQuota = this.antigravityAccounts?.hasConfiguredAccounts
      ? this.antigravityAccounts.buildQuotaView(agyQuota, now, managerSnapshot)
      : { provider: "antigravity", ...agyQuota };

    const sources = [
      {
        id: "opencodex",
        label: "OpenCodex",
        status: opencodexSourceStatus,
        updatedAt: opencodexUpdatedAt,
        complete: openView.complete !== false,
        message: opencodexMessage,
      },
      {
        id: "antigravity-log",
        label: "CC Switch 反重力日志",
        status: agyUsageSourceStatus,
        updatedAt: agyLogStatus.updatedAt,
        complete: agyUsageSourceStatus === "ok",
        message: agyError || agyLogStatus.message || null,
      },
      {
        id: "antigravity-quota",
        label: "agy 额度",
        status: sourceStatusLabel(agyQuota.status),
        updatedAt: agyQuota.observedAt,
        complete: agyQuota.t3 ? agyQuota.t3.every((r) => r.groups?.length) : Boolean(agyQuota.groups?.length),
        message: agyQuota.message || null,
      },
      managerSourceEntry(managerSnapshot),
    ];
    if (geminiWebQuotaView?.configured) {
      sources.push({
        id: "gemini-web-quota",
        label: "Gemini 网页额度",
        status: sourceStatusLabel(geminiWebQuotaView.status),
        updatedAt: geminiWebQuotaView.observedAt,
        complete: (geminiWebQuotaView.accounts || []).some((account) => account.status === "ok")
          || (geminiWebQuotaView.accounts || []).some((account) => account.status === "stale"),
        message: geminiWebQuotaView.message || null,
      });
    }

    sources.push(...this.#claudeSources(claudeQuotaView));
    const quotas = {
      codex: codexQuota,
      deepseek: deepseekQuota,
      antigravity: antigravityQuota,
    };
    if (geminiWebQuotaView?.configured) {
      quotas.geminiWeb = geminiWebQuotaView;
    }

    if (claudeQuotaView?.configured) quotas.claude = claudeQuotaView;

    return {
      serverTime: now,
      range: rangeDef.key,
      provider: providerFilter,
      account: accountFilter,
      summary,
      models,
      providers,
      quotas,
      sources,
    };
  }

  getRequests({
    range = "1h",
    provider = "all",
    account = "all",
    page = 1,
    pageSize = 50,
    now = Date.now(),
  } = {}) {
    const rangeDef = parseRange(range) || parseRange("1h");
    const providerFilter = parseProviderFilter(provider) || "all";
    const accountFilter = this.#accountFilter(providerFilter, account);
    const offset = (page - 1) * pageSize;
    const needed = Math.min(offset + pageSize, 100000);
    const warnings = [];

    let openResult = { total: 0, entries: [] };
    if (providerFilter !== "antigravity") {
      try {
        openResult = this.opencodex.queryLogs({
          rangeDef,
          providerFilter,
          now,
          limit: needed,
          offset: 0,
        });
      } catch {
        warnings.push("OpenCodex 请求日志暂不可用");
      }
    }

    let agyResult = { total: 0, entries: [], error: null };
    if (providerFilter === "all" || providerFilter === "antigravity") {
      agyResult = this.antigravityUsage.queryRequests({
        rangeWindow: rangeWindow(rangeDef, now),
        providerFilter,
        accountFilter,
        limit: needed,
        offset: 0,
        now,
      });
      if (agyResult.error) warnings.push(agyResult.error);
    }

    let claudeExclude = openResult.entries;
    if (this.claudeUsage && providerFilter !== "antigravity" && openResult.total > openResult.entries.length) {
      try {
        claudeExclude = this.opencodex.queryLogs({
          rangeDef,
          providerFilter,
          now,
          limit: 100000,
          offset: 0,
        }).entries;
      } catch {
        claudeExclude = openResult.entries;
      }
    }
    const claudeResult = (providerFilter !== "antigravity" && this.claudeUsage?.queryRequests({
      rangeWindow: rangeWindow(rangeDef, now),
      providerFilter,
      limit: needed,
      offset: 0,
      now,
      excludeEntries: claudeExclude,
    })) || { total: 0, entries: [] };
    if (claudeResult.error) warnings.push(claudeResult.error);
    const total = openResult.total + agyResult.total + claudeResult.total;
    const totalPages = Math.max(1, Math.ceil(total / pageSize));
    const merged = [...openResult.entries, ...agyResult.entries, ...claudeResult.entries].sort((a, b) => {
      if (b.ts !== a.ts) return b.ts - a.ts;
      return String(a.source || "").localeCompare(String(b.source || ""));
    });
    const entries = merged.slice(offset, offset + pageSize);

    return {
      serverTime: now,
      range: rangeDef.key,
      provider: providerFilter,
      account: accountFilter,
      page,
      pageSize,
      total,
      totalPages,
      entries,
      warnings,
    };
  }

  getHealth({ now = Date.now() } = {}) {
    const logStatus = this.opencodex.getLogStatus();
    const agyLogStatus = this.antigravityUsage.getStatus();
    const agyQuotaStatus = this.antigravityQuota.getStatus(now);
    const managerSnapshot = this.antigravityManager?.getSnapshot?.({ now }) || null;
    const sources = [
      {
        id: "opencodex-log",
        label: "OpenCodex 日志",
        status: logStatus.status,
        updatedAt: logStatus.updatedAt,
        message: logStatus.message,
      },
      {
        id: "antigravity-log",
        label: "CC Switch 反重力日志",
        status: agyLogStatus.status,
        updatedAt: agyLogStatus.updatedAt,
        message: agyLogStatus.message,
      },
      {
        id: "antigravity-quota",
        label: "agy 额度",
        status: agyQuotaStatus.status,
        updatedAt: agyQuotaStatus.observedAt,
        message: agyQuotaStatus.message,
      },
      managerSourceEntry(managerSnapshot),
    ];
    sources.push(...this.#claudeSources(this.claudeQuota?.getStatus(now)));
    if (this.#geminiWebEnabled()) {
      const geminiWebStatus = this.geminiWebQuota.getStatus?.(now)
        || this.geminiWebQuota.getSnapshot({ now, triggerRefresh: false });
      sources.push({
        id: "gemini-web-quota",
        label: "Gemini 网页额度",
        status: sourceStatusLabel(geminiWebStatus.status),
        updatedAt: geminiWebStatus.observedAt || null,
        message: geminiWebStatus.message || null,
      });
    }
    return {
      status: "ok",
      serverTime: now,
      sources,
    };
  }

  refresh() {
    if (this.refreshInFlight) return this.refreshInFlight;
    this.refreshInFlight = this.#performRefresh().finally(() => {
      this.refreshInFlight = null;
    });
    return this.refreshInFlight;
  }

  async #performRefresh() {
    this.opencodex.invalidateCaches();
    this.claudeUsage?.invalidate();
    const refreshTasks = [
      this.opencodex.refreshQuotaPool(),
      this.antigravityQuota.refresh(),
    ];
    const geminiEnabled = this.#geminiWebEnabled();
    refreshTasks.push(geminiEnabled ? this.geminiWebQuota.refresh() : null);
    const claudeEnabled = this.claudeQuota?.hasConfiguredOrDetected();
    if (claudeEnabled) refreshTasks.push(this.claudeQuota.refresh());
    const [opencodexResult, agyResult, geminiWebResult, claudeResult] = await Promise.allSettled(refreshTasks);

    const opencodexRefresh = opencodexResult.status === "fulfilled"
      ? opencodexResult.value
      : { codexOk: false, deepseekOk: false };
    const agyRefresh = agyResult.status === "fulfilled"
      ? agyResult.value
      : { ok: false, error: "反重力额度刷新失败" };
    const geminiWebRefresh = geminiEnabled
      ? (geminiWebResult?.status === "fulfilled"
        ? geminiWebResult.value
        : { ok: false, error: "Gemini 网页额度刷新失败" })
      : null;

    const snapshot = this.antigravityQuota.getSnapshot({ triggerRefresh: false });
    const services = {
      codex: {
        ok: opencodexRefresh.codexOk === true,
        error: opencodexRefresh.codexOk === true ? null : "Codex 额度刷新失败",
      },
      deepseek: {
        ok: opencodexRefresh.deepseekOk === true,
        error: opencodexRefresh.deepseekOk === true ? null : "DeepSeek 额度刷新失败",
      },
      antigravity: {
        ok: agyRefresh.ok === true,
        error: agyRefresh.ok === true ? null : (agyRefresh.error || "反重力额度刷新失败"),
      },
    };
    if (geminiEnabled) {
      services.geminiWeb = {
        ok: geminiWebRefresh.ok === true,
        error: geminiWebRefresh.ok === true ? null : (geminiWebRefresh.error || "Gemini 网页额度刷新失败"),
      };
    }
    const failed = [];
    if (claudeEnabled) {
      services.claude = claudeResult.status === "fulfilled"
        ? claudeResult.value : { ok: false, error: "Claude Code 缓存读取失败" };
      if (!services.claude.ok) failed.push("Claude Code");
    }
    if (!services.codex.ok) failed.push("Codex");
    if (!services.deepseek.ok) failed.push("DeepSeek");
    if (!services.antigravity.ok) failed.push("反重力");
    if (services.geminiWeb && !services.geminiWeb.ok) failed.push("Gemini 网页");
    const ok = failed.length === 0;
    return {
      ok,
      refreshedAt: new Date().toISOString(),
      antigravityQuota: snapshot,
      services,
      message: ok
        ? "额度与数据已刷新"
        : `部分额度刷新失败（${failed.join("、")}），已保留上次快照`,
    };
  }

  close() {
    this.opencodex.close?.();
    this.antigravityUsage.close?.();
    this.antigravityQuota.stop?.();
    this.geminiWebQuota?.stop?.();
  }
}
