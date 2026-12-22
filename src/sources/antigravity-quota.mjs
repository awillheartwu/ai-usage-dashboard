import { queryT3Accounts } from "./t3-agy-quota.mjs";
import { execFile } from "node:child_process";
import { readJsonSnapshot, writeJsonSnapshot } from "../cache.mjs";
import { normalizeAgyUsageJson } from "../normalize.mjs";

function isoFromMs(value) {
  return Number.isFinite(value) ? new Date(value).toISOString() : null;
}

function parseIsoMs(value) {
  if (typeof value !== "string") return null;
  const ms = Date.parse(value);
  return Number.isFinite(ms) ? ms : null;
}

function friendlyError(error) {
  const message = String(error?.message || "");
  if (message.includes("未找到 agy")) return "未找到 agy 命令";
  if (message.includes("超时") || error?.killed || error?.signal) {
    return "agy 额度查询超时";
  }
  if (message.includes("有效 JSON")) return "agy 未返回有效 JSON";
  if (message.includes("没有返回可用额度") || message.includes("额度分组")) {
    return "agy 没有返回可用额度";
  }
  return "agy 额度查询失败";
}

function bucketOrder(bucket) {
  const window = String(bucket?.window || "").toLowerCase();
  const id = String(bucket?.id || "").toLowerCase();
  if (window === "5h" || id.includes("5h") || id.includes("five")) return 0;
  if (window === "daily" || id.includes("daily")) return 1;
  if (window === "weekly" || id.includes("weekly")) return 2;
  if (window === "monthly" || id.includes("monthly")) return 3;
  return 9;
}

export class AntigravityQuotaSource {
  constructor(config, { accounts = null } = {}) {
    this.config = config;
    this.accounts = accounts;
    this.cacheFile = config.antigravityQuotaCacheFile;
    this.refreshMs = config.quotaRefreshMs;
    this.timeoutMs = config.agyTimeoutMs;
    this.agyBin = config.agyBin;
    this.snapshot = config.t3AgyLive ? null : this.#loadSnapshot();
    this.controller = new AbortController();
    this.lastError = null;
    this.inFlight = null;
    this.timer = null;
  }

  #loadSnapshot() {
    const stored = readJsonSnapshot(this.cacheFile);
    if (
      stored &&
      typeof stored === "object" &&
      parseIsoMs(stored.observedAt) !== null &&
      Array.isArray(stored.groups) &&
      stored.groups.length > 0
    ) {
      return {
        observedAt: stored.observedAt,
        accountId: typeof stored.accountId === "string" ? stored.accountId : null,
        groups: stored.groups.map((group) => ({
          ...group,
          buckets: Array.isArray(group.buckets)
            ? [...group.buckets].sort((a, b) => bucketOrder(a) - bucketOrder(b))
            : [],
        })),
      };
    }
    return null;
  }

  #persistSnapshot(snapshot) {
    writeJsonSnapshot(this.cacheFile, {
      version: 1,
      observedAt: snapshot.observedAt,
      accountId: snapshot.accountId ?? null,
      groups: snapshot.groups,
    });
  }

  #runAgy() {
    return new Promise((resolve, reject) => {
      execFile(
        this.agyBin,
        ["usage", "--json"],
        {
          encoding: "utf8",
          timeout: this.timeoutMs,
          maxBuffer: 2 * 1024 * 1024,
          windowsHide: true,
        },
        (error, stdout) => {
          if (error) {
            if (error.code === "ENOENT") {
              reject(new Error("未找到 agy"));
              return;
            }
            if (error.killed || error.signal || error.code === "ETIMEDOUT") {
              reject(new Error("agy 超时"));
              return;
            }
            reject(new Error("agy 执行失败"));
            return;
          }
          const text = String(stdout || "").trim();
          let parsed;
          try {
            parsed = JSON.parse(text);
          } catch {
            reject(new Error("agy 未返回有效 JSON"));
            return;
          }
          resolve(parsed);
        },
      );
    });
  }

  async refresh() {
    if (this.inFlight) return this.inFlight;
    this.inFlight = (async () => {
      try {
        if (this.config.t3AgyLive) {
          const results = await queryT3Accounts(this.config, this.controller.signal);
          if (results) {
            const good = results.filter((r) => r.groups?.length);
            this.snapshot = {
              observedAt: new Date().toISOString(), t3: results,
              groups: good.find((r) => r.id === this.accounts?.getActiveAccountId())?.groups ?? [],
            };
            this.lastError = good.length === results.length ? null : "部分 T3 账号未能刷新";
            return { ok: !this.lastError, snapshot: this.snapshot, error: this.lastError };
          }
          if (this.snapshot?.t3) this.snapshot = null;
        }
        this.controller.signal.throwIfAborted();
        const raw = await this.#runAgy();
        const snapshot = normalizeAgyUsageJson(raw, Date.now());
        snapshot.accountId = this.#currentAccountId(snapshot) || null;
        this.snapshot = snapshot;
        this.lastError = null;
        this.#persistSnapshot(snapshot);
        return { ok: true, snapshot, error: null };
      } catch (error) {
        const message = friendlyError(error);
        this.lastError = message;
        return { ok: false, snapshot: this.snapshot, error: message };
      } finally {
        this.inFlight = null;
      }
    })();
    return this.inFlight;
  }

  getSnapshot({ now = Date.now(), triggerRefresh = false } = {}) {
    const observedMs = parseIsoMs(this.snapshot?.observedAt);
    const ageMs = observedMs === null ? Infinity : Math.max(0, now - observedMs);
    if (this.snapshot?.t3) {
      if (triggerRefresh && ageMs >= this.refreshMs && !this.inFlight) void this.refresh();
      return {
        ...this.snapshot, status: this.snapshot.t3.some((r) => r.groups?.length) ? "ok" : "unavailable",
        stale: ageMs > this.refreshMs * 2, refreshing: Boolean(this.inFlight), message: this.lastError,
      };
    }
    const currentAccountId = this.accounts?.hasConfiguredAccounts
      ? (this.#inferAccountId(this.snapshot, now) || this.accounts.getActiveAccountId(now))
      : null;
    const accountMismatch = Boolean(this.accounts?.hasConfiguredAccounts)
      && (this.snapshot?.accountId ?? null) !== currentAccountId;
    const needsRefresh = !this.snapshot || ageMs >= this.refreshMs || accountMismatch;
    const stale =
      Boolean(this.snapshot) &&
      (ageMs > this.refreshMs * 2 || (this.lastError !== null && ageMs >= this.refreshMs));

    if (triggerRefresh && needsRefresh && !this.inFlight) {
      void this.refresh();
    }
    const refreshing = Boolean(this.inFlight);

    if (this.snapshot) {
      let status = "ok";
      let message = null;
      if (this.lastError && needsRefresh) {
        status = "stale";
        message = this.lastError;
      } else if (stale) {
        status = "stale";
        message = "额度缓存较旧";
      }
      return {
        status,
        observedAt: this.snapshot.observedAt,
        accountId: this.snapshot.accountId ?? null,
        stale,
        refreshing,
        groups: this.snapshot.groups,
        message,
      };
    }

    if (refreshing) {
      return {
        status: "refreshing",
        observedAt: null,
        accountId: currentAccountId,
        stale: false,
        refreshing: true,
        groups: [],
        message: "正在通过 agy 查询额度",
      };
    }
    if (this.lastError) {
      return {
        status: "error",
        observedAt: null,
        accountId: null,
        stale: false,
        refreshing: false,
        groups: [],
        message: this.lastError,
      };
    }
    return {
      status: "unavailable",
      observedAt: null,
      accountId: currentAccountId,
      stale: false,
      refreshing: false,
      groups: [],
      message: "尚未获取反重力额度",
    };
  }

  warm() {
    if (this.snapshot?.t3) { this.getSnapshot({ triggerRefresh: true }); return; }
    const observedMs = parseIsoMs(this.snapshot?.observedAt);
    const ageMs = observedMs === null ? Infinity : Math.max(0, Date.now() - observedMs);
    const currentAccountId = this.accounts?.hasConfiguredAccounts
      ? (this.#inferAccountId(this.snapshot, Date.now()) || this.accounts.getActiveAccountId(Date.now()))
      : null;
    const accountMismatch = Boolean(this.accounts?.hasConfiguredAccounts)
      && (this.snapshot?.accountId ?? null) !== currentAccountId;
    if (!this.inFlight && (!this.snapshot || ageMs >= this.refreshMs || accountMismatch)) {
      void this.refresh();
    }
  }

  startAutoRefresh() {
    if (this.timer) return;
    this.warm();
    this.timer = setInterval(() => {
      if (!this.inFlight) void this.refresh();
    }, this.refreshMs);
    this.timer.unref?.();
  }

  stop() {
    this.controller.abort();
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  getStatus(now = Date.now()) {
    const view = this.getSnapshot({ now, triggerRefresh: false });
    return {
      status: view.status,
      observedAt: view.observedAt,
      stale: view.stale,
      message: view.message,
    };
  }

  observedAtIso(value = Date.now()) {
    return isoFromMs(value);
  }

  #inferAccountId(snapshot, now = Date.now()) {
    if (!snapshot || !Array.isArray(snapshot.groups) || snapshot.groups.length === 0) return null;
    return this.accounts?.resolveLiveAccountId?.(snapshot, now) || null;
  }

  #currentAccountId(snapshot, now = Date.now()) {
    if (!this.accounts?.hasConfiguredAccounts) return null;
    return this.#inferAccountId(snapshot, now) || this.accounts.getActiveAccountId(now) || null;
  }
}
