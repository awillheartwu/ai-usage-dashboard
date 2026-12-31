import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { isStale, readJsonSnapshot, writeJsonSnapshot } from "../cache.mjs";

const TIER_DEFS = [
  { name: "agy_gemini_five_hour", group: "Gemini", id: "gemini-5h", label: "5 小时", window: "5h", order: 0 },
  { name: "agy_gemini_weekly", group: "Gemini", id: "gemini-weekly", label: "每周", window: "weekly", order: 1 },
  { name: "agy_third_party_five_hour", group: "Claude / GPT", id: "3p-5h", label: "5 小时", window: "5h", order: 0 },
  { name: "agy_third_party_weekly", group: "Claude / GPT", id: "3p-weekly", label: "每周", window: "weekly", order: 1 },
];
const TIER_BY_NAME = new Map(TIER_DEFS.map((def) => [def.name, def]));
const GROUP_ORDER = ["Gemini", "Claude / GPT"];
const EMAIL_PATTERN = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/;
const T3_LOG_PATTERNS = [
  /applyAuthResult:\s*email=([^\s,]+)/i,
  /OAuth:\s*authenticated successfully as\s+([^\s,]+)/i,
  /consumerOAuth:\s*authenticated successfully as\s+([^\s,]+)/i,
];
const UUID_PATTERN = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;

function isoFromMs(value) {
  return Number.isFinite(value) ? new Date(value).toISOString() : null;
}

function isoOrNull(value) {
  if (typeof value !== "string" || !value.trim()) return null;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? new Date(parsed).toISOString() : null;
}

function numberOrNull(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim() !== "") {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function observedAtMs(value) {
  if (typeof value !== "string" || !value.trim()) return null;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : null;
}

function profileHash(providerId) {
  return crypto.createHash("sha256").update(String(providerId)).digest("hex");
}

function emailHash(value) {
  if (typeof value !== "string") return null;
  const email = value.trim().toLowerCase();
  if (!EMAIL_PATTERN.test(email)) return null;
  return crypto.createHash("sha256").update(email).digest("hex");
}

function readJsonFile(filePath) {
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch {
    return null;
  }
}

function authEmailFromLine(line) {
  if (!/applyAuthResult|authenticated successfully/i.test(line)) return null;
  for (const pattern of T3_LOG_PATTERNS) {
    const match = line.match(pattern);
    if (!match) continue;
    const email = match[1].match(EMAIL_PATTERN)?.[0];
    if (email) return email;
  }
  return null;
}

function tiersToGroups(tiers) {
  const groups = new Map();
  for (const tier of Array.isArray(tiers) ? tiers : []) {
    const def = TIER_BY_NAME.get(String(tier?.name || ""));
    if (!def) continue;
    const usedRaw = numberOrNull(tier?.utilization);
    if (usedRaw === null) continue;
    const usedPercent = Math.max(0, Math.min(100, usedRaw));
    const bucket = {
      id: def.id,
      label: def.label,
      window: def.window,
      order: def.order,
      remainingPercent: Math.max(0, 100 - usedPercent),
      usedPercent,
      resetsAt: isoOrNull(tier?.resetsAt),
      rawName: def.name,
      description: "",
    };
    if (!groups.has(def.group)) groups.set(def.group, new Map());
    groups.get(def.group).set(def.id, bucket);
  }
  return [...groups.entries()]
    .sort(([a], [b]) => GROUP_ORDER.indexOf(a) - GROUP_ORDER.indexOf(b))
    .map(([name, buckets]) => ({
      name,
      buckets: [...buckets.values()]
        .sort((a, b) => a.order - b.order)
        .map(({ order, ...bucket }) => bucket),
    }));
}

export class AntigravityAccounts {
  constructor(config, { manager = null } = {}) {
    this.config = config;
    this.accounts = Array.isArray(config.antigravityAccounts)
      ? config.antigravityAccounts.map((account) => ({ ...account }))
      : [];
    this.byId = new Map(this.accounts.map((account) => [account.id, account]));
    this.timelineFile = config.antigravityTimelineFile;
    this.manager = manager;
    this.systemTokenFile = config.antigravitySystemTokenFile || null;
    this.emailHashToAccountId = new Map();
    for (const account of this.accounts) {
      if (!account.emailHash) continue;
      this.emailHashToAccountId.set(
        account.emailHash,
        this.emailHashToAccountId.has(account.emailHash) ? null : account.id,
      );
    }
  }

  get hasConfiguredAccounts() {
    return this.accounts.length > 0;
  }

  accountIds() {
    return this.accounts.map((account) => account.id);
  }

  list() {
    return this.accounts.map((account) => ({ ...account }));
  }

  labelFor(accountId) {
    if (accountId === "unknown") return "未归属";
    return this.byId.get(accountId)?.label || accountId || "未知";
  }

  getT3ConversationsDir(account) {
    if (!account?.t3ProviderId) return null;
    return path.join(
      this.config.t3UserdataDir,
      "providers",
      "antigravity",
      profileHash(account.t3ProviderId),
      "antigravity-acp",
      "conversations",
    );
  }

  #identityFromFile(filePath) {
    if (!filePath) return null;
    const parsed = readJsonFile(filePath);
    if (!parsed || typeof parsed !== "object") return null;
    for (const key of ["id_token_email", "email"]) {
      const hash = emailHash(parsed[key]);
      if (hash) return hash;
    }
    return null;
  }

  #listT3Profiles() {
    if (!this.config.t3UserdataDir) return [];
    const root = path.join(this.config.t3UserdataDir, "providers", "antigravity");
    let entries;
    try {
      entries = fs.readdirSync(root, { withFileTypes: true });
    } catch {
      return [];
    }
    const profiles = [];
    for (const entry of entries) {
      if (!entry.isDirectory()) continue;
      const acpDir = path.join(root, entry.name, "antigravity-acp");
      const conversationsDir = path.join(acpDir, "conversations");
      let files;
      try {
        files = fs.readdirSync(conversationsDir).filter((file) => file.endsWith(".db"));
      } catch {
        continue;
      }
      if (files.length === 0) continue;
      profiles.push({
        hash: entry.name.toLowerCase(),
        conversationsDir,
        logDir: path.join(acpDir, "log"),
        tokenFile: path.join(acpDir, "antigravity-oauth-token"),
        conversationIds: new Set(files.map((file) => file.slice(0, -3).toLowerCase())),
      });
    }
    return profiles;
  }

  #readT3LogAttribution(logDir, conversationIds) {
    const attribution = new Map();
    if (this.emailHashToAccountId.size === 0 || conversationIds.size === 0) return attribution;
    let files;
    try {
      files = fs.readdirSync(logDir).filter((file) => file.endsWith(".log"));
    } catch {
      return attribution;
    }
    for (const file of files) {
      const filePath = path.join(logDir, file);
      let text;
      try {
        if (fs.statSync(filePath).size >= 16 * 1024 * 1024) continue;
        text = fs.readFileSync(filePath, "utf8");
      } catch {
        continue;
      }
      const identities = new Set();
      for (const line of text.split(/\r?\n/)) {
        const email = authEmailFromLine(line);
        const hash = email ? emailHash(email) : null;
        if (hash) identities.add(hash);
      }
      if (identities.size === 0) continue;
      const seen = new Set();
      for (const match of text.matchAll(UUID_PATTERN)) {
        const id = match[0].toLowerCase();
        if (!conversationIds.has(id) || seen.has(id)) continue;
        seen.add(id);
        let entry = attribution.get(id);
        if (!entry) {
          entry = new Set();
          attribution.set(id, entry);
        }
        for (const hash of identities) entry.add(hash);
      }
    }
    return attribution;
  }

  #readCcSwitchAccounts() {
    try {
      const parsed = JSON.parse(fs.readFileSync(this.config.agyAccountsFile, "utf8"));
      const accounts = {};
      for (const [id, raw] of Object.entries(parsed?.accounts || {})) {
        if (!raw || typeof raw !== "object") continue;
        const queriedAt = numberOrNull(raw.last_quota?.queriedAt);
        accounts[id] = {
          authenticatedAt: numberOrNull(raw.authenticated_at)
            ? Number(raw.authenticated_at) * 1000
            : null,
          requiresReauth: raw.requires_reauth === true,
          lastQuotaQueriedAt: queriedAt,
          lastQuotaTiers: Array.isArray(raw.last_quota?.tiers)
            ? raw.last_quota.tiers.map((tier) => ({
                name: tier?.name || "",
                utilization: numberOrNull(tier?.utilization),
                resetsAt: isoOrNull(tier?.resetsAt),
              }))
            : [],
        };
      }
      return accounts;
    } catch {
      return {};
    }
  }

  #accountStates(ccAccounts) {
    return this.accounts.map((account) => {
      const cc = account.ccSwitchAccountId ? ccAccounts[account.ccSwitchAccountId] : null;
      return {
        ...account,
        authenticatedAt: cc?.authenticatedAt ?? null,
        requiresReauth: cc?.requiresReauth === true,
        lastQuotaQueriedAt: cc?.lastQuotaQueriedAt ?? null,
        cachedGroups: cc ? tiersToGroups(cc.lastQuotaTiers) : [],
      };
    });
  }

  getActiveAccountId(now = Date.now(), activeHint = null) {
    if (!this.hasConfiguredAccounts) return null;
    const override = this.config.activeAntigravityAccount;
    if (override && this.byId.has(override)) return override;
    if (activeHint && this.byId.has(activeHint)) return activeHint;
    const states = this.#accountStates(this.#readCcSwitchAccounts());
    let active = null;
    let latest = -Infinity;
    for (const account of states) {
      const queriedAt = account.lastQuotaQueriedAt;
      if (Number.isFinite(queriedAt) && queriedAt > latest) {
        latest = queriedAt;
        active = account.id;
      }
    }
    return active || states[0]?.id || null;
  }

  #loadTimeline() {
    const stored = readJsonSnapshot(this.timelineFile);
    const entries = Array.isArray(stored?.entries)
      ? stored.entries
          .filter((entry) =>
            entry &&
            this.byId.has(entry.accountId) &&
            Number.isFinite(entry.since))
          .map((entry) => ({ accountId: entry.accountId, since: entry.since }))
          .sort((a, b) => a.since - b.since)
      : [];
    return entries;
  }

  #updateTimeline(accountStates, activeId, now) {
    let entries = this.#loadTimeline();
    let changed = false;
    if (entries.length === 0 && accountStates.length > 0) {
      const withAuth = accountStates
        .filter((account) => Number.isFinite(account.authenticatedAt))
        .sort((a, b) => a.authenticatedAt - b.authenticatedAt);
      if (withAuth.length > 0) {
        entries.push({ accountId: withAuth[0].id, since: 0 });
        for (const account of withAuth.slice(1)) {
          entries.push({ accountId: account.id, since: account.authenticatedAt });
        }
      } else {
        entries.push({ accountId: accountStates[0].id, since: 0 });
      }
      changed = true;
    }
    const last = entries[entries.length - 1];
    if (activeId && last?.accountId !== activeId) {
      const activeState = accountStates.find((account) => account.id === activeId);
      const lastSince = last?.since ?? 0;
      const candidate = activeState?.lastQuotaQueriedAt
        || activeState?.authenticatedAt
        || now;
      const since = Math.max(lastSince + 1, candidate > lastSince ? candidate : now);
      entries.push({ accountId: activeId, since });
      changed = true;
    }
    if (changed) {
      entries = entries.sort((a, b) => a.since - b.since).slice(-200);
      writeJsonSnapshot(this.timelineFile, { version: 1, entries });
    }
    return entries;
  }

  getState(now = Date.now(), activeHint = null) {
    const ccAccounts = this.#readCcSwitchAccounts();
    const accountStates = this.#accountStates(ccAccounts);
    const activeId = this.getActiveAccountId(now, activeHint);
    const timeline = this.#updateTimeline(accountStates, activeId, now);
    return { accounts: accountStates, activeId, timeline };
  }

  getSessionAccountMap(now = Date.now()) {
    const state = this.getState(now);
    const map = new Map();
    const staticAccountByProfile = new Map();
    for (const account of state.accounts) {
      if (!account.t3ProviderId) continue;
      const key = profileHash(account.t3ProviderId);
      staticAccountByProfile.set(
        key,
        staticAccountByProfile.has(key) ? null : account.id,
      );
    }
    const useEmailIdentities = this.emailHashToAccountId.size > 0;
    const systemTokenIdentity = useEmailIdentities
      ? this.#identityFromFile(this.systemTokenFile)
      : null;
    const t3Found = new Map();
    for (const profile of this.#listT3Profiles()) {
      const logAttribution = this.#readT3LogAttribution(profile.logDir, profile.conversationIds);
      const profileTokenIdentity = useEmailIdentities
        ? this.#identityFromFile(profile.tokenFile)
        : null;
      const fallbackIdentity = profileTokenIdentity
        || systemTokenIdentity
        || `profile:${profile.hash}`;
      for (const id of profile.conversationIds) {
        const identities = logAttribution.get(id) ?? [fallbackIdentity];
        let set = t3Found.get(id);
        if (!set) {
          set = new Set();
          t3Found.set(id, set);
        }
        for (const identity of identities) set.add(identity);
      }
    }
    for (const [id, identities] of t3Found) {
      if (identities.size !== 1) continue;
      const [identity] = identities;
      const accountId = identity.startsWith("profile:")
        ? staticAccountByProfile.get(identity.slice("profile:".length)) || null
        : this.emailHashToAccountId.get(identity) || null;
      if (accountId) map.set(id, accountId);
    }

    const nativeDirs = [
      this.config.nativeAntigravityConversations,
      this.config.nativeAntigravityCliConversations,
    ];
    for (const dir of nativeDirs) {
      if (!dir) continue;
      let files;
      try {
        files = fs.readdirSync(dir).filter((file) => file.endsWith(".db"));
      } catch {
        continue;
      }
      for (const file of files) {
        // Native timestamps must not override T3 ownership or resolve a T3 conflict.
        const sessionId = file.slice(0, -3);
        if (t3Found.has(sessionId.toLowerCase())) continue;
        let mtimeMs = now;
        try {
          mtimeMs = fs.statSync(path.join(dir, file)).mtimeMs;
        } catch {
          /* keep fallback */
        }
        let accountId = state.timeline[0]?.accountId || state.activeId;
        for (const entry of state.timeline) {
          if (entry.since <= mtimeMs) accountId = entry.accountId;
          else break;
        }
        if (accountId) map.set(sessionId, accountId);
      }
    }
    return map;
  }

  getSessionIdsForAccount(accountId, now = Date.now()) {
    if (!accountId || accountId === "all") return null;
    const map = this.getSessionAccountMap(now);
    const ids = [];
    for (const [sessionId, mappedAccountId] of map) {
      if (mappedAccountId === accountId) ids.push(sessionId);
    }
    return ids;
  }

  /**
   * Identify which configured account produced an `agy usage --json` snapshot
   * by comparing its quota windows with Antigravity Manager's per-account
   * snapshots. This avoids trusting Manager's index, which can lag behind the
   * system keychain.
   */
  resolveLiveAccountId(liveSnapshot, now = Date.now(), managerSnapshot = undefined) {
    if (!this.hasConfiguredAccounts) return null;
    if (!Array.isArray(liveSnapshot?.groups) || liveSnapshot.groups.length === 0) return null;
    const manager = managerSnapshot === undefined
      ? this.manager?.getSnapshot?.({ now })
      : managerSnapshot;
    if (!manager?.accounts) return null;

    const liveBuckets = [];
    for (const group of liveSnapshot.groups) {
      for (const bucket of Array.isArray(group?.buckets) ? group.buckets : []) {
        if (!group?.name || !bucket) continue;
        liveBuckets.push({
          key: `${group.name}\0${bucket.id || bucket.window || ""}`,
          remainingPercent: numberOrNull(bucket.remainingPercent),
          resetsAt: isoOrNull(bucket.resetsAt),
        });
      }
    }
    if (liveBuckets.length === 0) return null;

    const scored = [];
    for (const account of this.accounts) {
      const candidate = manager.accounts[account.id];
      if (!candidate || !Array.isArray(candidate.groups) || candidate.groups.length === 0) continue;
      const candidateBuckets = new Map();
      for (const group of candidate.groups) {
        for (const bucket of Array.isArray(group?.buckets) ? group.buckets : []) {
          if (!group?.name || !bucket) continue;
          candidateBuckets.set(`${group.name}\0${bucket.id || bucket.window || ""}`, bucket);
        }
      }

      let compared = 0;
      let penalty = 0;
      for (const live of liveBuckets) {
        const other = candidateBuckets.get(live.key);
        if (!other) continue;
        compared += 1;
        const otherPercent = numberOrNull(other.remainingPercent);
        penalty += live.remainingPercent !== null && otherPercent !== null
          ? Math.min(100, Math.abs(live.remainingPercent - otherPercent))
          : 25;
        const otherReset = isoOrNull(other.resetsAt);
        if (live.resetsAt && otherReset) {
          penalty += Math.min(
            30,
            Math.abs(Date.parse(live.resetsAt) - Date.parse(otherReset)) / (15 * 60 * 1000),
          );
        }
      }
      if (compared > 0) {
        scored.push({
          accountId: account.id,
          penalty: penalty + (liveBuckets.length - compared) * 25,
        });
      }
    }

    if (scored.length === 0) return null;
    scored.sort((a, b) => a.penalty - b.penalty);
    if (scored.length === 1) return scored[0].accountId;
    if (scored[1].penalty - scored[0].penalty < 10) return null;
    return scored[0].accountId;
  }

  buildQuotaView(liveSnapshot, now = Date.now(), managerSnapshot = null) {
    if (!this.hasConfiguredAccounts) return null;
    const resolvedLiveAccountId = liveSnapshot?.t3 ? null : this.resolveLiveAccountId(liveSnapshot, now, managerSnapshot);
    const liveAccountId = resolvedLiveAccountId
      || this.getActiveAccountId(now)
      || (this.byId.has(liveSnapshot?.accountId) ? liveSnapshot.accountId : null);
    const state = this.getState(now, liveAccountId);
    const liveHasGroups = Array.isArray(liveSnapshot?.groups) && liveSnapshot.groups.length > 0;
    const accountViews = state.accounts.map((account) => {
      const active = account.id === state.activeId;
      const isLiveAccount = liveAccountId === account.id;
      const managerView = managerSnapshot?.accounts?.[account.id] || null;
      const candidates = [];

      const t3 = liveSnapshot?.t3?.find((item) => item.id === account.id);
      if (t3?.groups?.length) {
        return {
          id: account.id, label: account.label, active, status: liveSnapshot.stale ? "stale" : "ok",
          source: "t3", cached: false, observedAt: t3.observedAt, stale: liveSnapshot.stale,
          refreshing: liveSnapshot.refreshing, groups: t3.groups, message: null,
        };
      }
      if (!liveSnapshot?.t3 && isLiveAccount && liveHasGroups) {
        candidates.push({
          id: account.id,
          label: account.label,
          active,
          status: liveSnapshot.status || "ok",
          source: "live",
          cached: false,
          observedAt: liveSnapshot.observedAt || null,
          stale: Boolean(liveSnapshot.stale),
          refreshing: Boolean(liveSnapshot.refreshing),
          groups: liveSnapshot.groups,
          message: liveSnapshot.message || null,
          _observedMs: observedAtMs(liveSnapshot.observedAt) ?? -Infinity,
          _priority: 3,
        });
      }

      if (Array.isArray(managerView?.groups) && managerView.groups.length > 0) {
        candidates.push({
          id: account.id,
          label: account.label,
          active,
          status: "ok",
          source: "manager",
          cached: false,
          observedAt: managerView.observedAt || null,
          stale: Boolean(managerView.stale),
          refreshing: active && Boolean(liveSnapshot?.refreshing),
          groups: managerView.groups,
          message: managerView.message || null,
          _observedMs: observedAtMs(managerView.observedAt) ?? -Infinity,
          _priority: 2,
        });
      }

      if (account.cachedGroups.length > 0) {
        const observedAt = isoFromMs(account.lastQuotaQueriedAt);
        candidates.push({
          id: account.id,
          label: account.label,
          active,
          status: "ok",
          source: "cache",
          cached: true,
          observedAt,
          stale: isStale(observedAt, now, 60 * 60 * 1000),
          refreshing: active && Boolean(liveSnapshot?.refreshing),
          groups: account.cachedGroups,
          message: null,
          _observedMs: observedAtMs(observedAt) ?? -Infinity,
          _priority: 1,
        });
      }

      if (candidates.length > 0) {
        const chosen = candidates.reduce((best, candidate) => {
          if (candidate._observedMs > best._observedMs) return candidate;
          if (candidate._observedMs === best._observedMs && candidate._priority > best._priority) {
            return candidate;
          }
          return best;
        });
        const { _observedMs, _priority, ...view } = chosen;
        return t3?.message ? { ...view, message: t3.message } : view;
      }

      const refreshing = active && Boolean(liveSnapshot?.refreshing || liveSnapshot?.status === "refreshing");
      return {
        id: account.id,
        label: account.label,
        active,
        status: refreshing ? "refreshing" : "unavailable",
        source: "unavailable",
        cached: false,
        observedAt: null,
        stale: false,
        refreshing,
        groups: [],
        message: t3?.message || (account.requiresReauth
          ? "登录凭据已失效，请重新登录"
          : (refreshing
            ? "正在通过 agy 查询额度…"
            : (active && liveSnapshot?.message
              ? liveSnapshot.message
              : (managerView?.message || "切换到此账号并刷新后可获得额度")))),
      };
    });
    const activeView = accountViews.find((account) => account.active) || accountViews[0] || null;
    const latestObserved = accountViews
      .map((account) => account.observedAt)
      .filter(Boolean)
      .sort()
      .at(-1) || null;
    const anyGroups = accountViews.some((account) => account.groups.length > 0);
    const stale = activeView && activeView.groups.length > 0
      ? Boolean(activeView.stale)
      : Boolean(liveSnapshot?.stale);
    return {
      provider: "antigravity",
      status: anyGroups ? "ok" : (liveSnapshot?.status || "unavailable"),
      activeAccountId: state.activeId,
      observedAt: latestObserved,
      stale,
      refreshing: Boolean(liveSnapshot?.refreshing),
      groups: activeView?.groups || [],
      message: liveSnapshot?.message || null,
      accounts: accountViews,
    };
  }
}
