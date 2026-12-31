import fs from "node:fs";
import path from "node:path";
import { claudeHash } from "../config.mjs";

function planFor(account) {
  const tiers = [account.organizationRateLimitTier, account.seatTier, account.organizationType, account.plan, account.rateLimitTier]
    .filter((v) => typeof v === "string").map((v) => v.toLowerCase());
  for (const [token, label] of [["max_20x", "Max 20x"], ["max_5x", "Max 5x"], ["max", "Max"],
    ["enterprise", "Enterprise"], ["team", "Team"], ["pro", "Pro"]]) {
    if (tiers.some((v) => v === token || v.endsWith("_" + token))) return label;
  }
  return null;
}

function windowsFor(usage) {
  const result = [];
  const limits = Array.isArray(usage.limits) ? usage.limits : [];
  for (const [field, id, label, kind] of [
    ["five_hour", "5h", "5 小时", "session"], ["seven_day", "7d", "每周", "weekly_all"],
    ["seven_day_opus", "Opus 7d", "Opus 7d"], ["seven_day_sonnet", "Sonnet 7d", "Sonnet 7d"],
  ]) {
    let item = usage[field];
    let used = [item?.utilization_precise, item?.utilization].find(Number.isFinite);
    if (used == null && kind) {
      item = limits.find((limit) => limit?.kind === kind);
      used = [item?.percent_precise, item?.percent].find(Number.isFinite);
    }
    if (used == null) continue;
    const reset = item.resets_at ?? item.resetsAt;
    const ts = typeof reset === "string" ? Date.parse(reset) : NaN;
    const usedPercent = Math.min(100, Math.max(0, used));
    result.push({ id, label, usedPercent, remainingPercent: 100 - usedPercent,
      resetsAt: Number.isFinite(ts) ? new Date(ts).toISOString() : null });
  }
  return result;
}

const MAX_CONFIG_BYTES = 16 * 1024 * 1024;

function isRealDir(dirPath) {
  try {
    const stat = fs.lstatSync(dirPath);
    return stat.isDirectory() && !stat.isSymbolicLink();
  } catch {
    return false;
  }
}

function readSafeJson(filePath) {
  const fd = fs.openSync(filePath, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
  try {
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size <= 0 || stat.size > MAX_CONFIG_BYTES) return null;
    const raw = JSON.parse(fs.readFileSync(fd, "utf8"));
    return { raw, mtimeMs: stat.mtimeMs };
  } finally {
    fs.closeSync(fd);
  }
}

function candidate(file, local, accounts, now) {
  const loaded = readSafeJson(file);
  if (!loaded) return null;
  const { raw, mtimeMs } = loaded;
  const cache = raw?.cachedUsageUtilization;
  if (!cache?.utilization) return null;
  const windows = windowsFor(cache.utilization);
  if (!windows.length) return null;
  const oauth = raw.oauthAccount ?? {};
  const cached = claudeHash(cache.accountUuid), owner = claudeHash(oauth.accountUuid);
  const uuid = cached ?? owner;
  const consistent = !cached || !owner || cached === owner;
  const email = consistent && claudeHash(oauth.emailAddress);
  const match = accounts.find((a) => uuid && a.accountUuidHash === uuid)
    ?? accounts.find((a) => email && a.emailHash === email && (!uuid || !a.accountUuidHash))
    ?? accounts.find((a) => local && a.ccSwitchLocalIdHash === local && (!uuid || !a.accountUuidHash));
  const t = cache.fetchedAtMs;
  const time = Number.isFinite(t) && t > 0 && t <= 8.64e15 ? (t > 1e11 ? t : t * 1000) : mtimeMs;
  const stale = now - time > 3600000;
  const id = match?.id ?? (local ? "ccs-" + local.slice(0, 12) : "local");
  return { uuid, time, match, account: {
    id, label: match?.label ?? (local ? "CCS " + local.slice(0, 6) : "本地账号"),
    active: !local, plan: consistent ? planFor(oauth) : null, source: local ? "ccs-cache" : "claude-cache",
    status: stale ? "stale" : "ok", observedAt: new Date(time).toISOString(), stale, windows, message: null,
  } };
}

export class ClaudeQuotaSource {
  constructor(config) { this.config = config; }

  getSnapshot({ now = Date.now() } = {}) {
    const { claudeAccounts = [], claudeJsonFile, ccSwitchClaudeAccountsDir: root } = this.config;
    const files = [[claudeJsonFile, null]];
    if (root && isRealDir(path.dirname(root)) && isRealDir(root)) {
      try {
        for (const item of fs.readdirSync(root, { withFileTypes: true })) {
          const acctDir = path.join(root, item.name);
          const cfgDir = path.join(acctDir, "config");
          if (item.isDirectory() && !item.isSymbolicLink() && isRealDir(cfgDir)) {
            files.push([path.join(cfgDir, ".claude.json"), claudeHash(item.name)]);
          }
        }
      } catch { /* CC Switch is optional. */ }
    }
    const candidates = [];
    for (const [file, local] of files) {
      try {
        const result = candidate(file, local, claudeAccounts, now);
        if (result) candidates.push(result);
      } catch { /* A missing or malformed cache must not expose paths or block other accounts. */ }
    }
    candidates.sort((a, b) => b.time - a.time || Number(b.account.active) - Number(a.account.active));
    const active = candidates.find((c) => c.account.active);
    const ids = new Set(), uuids = new Set(), accounts = [];
    for (const { account, uuid, match } of candidates) {
      if (uuid && !match) {
        const known = candidates.find((c) => c.uuid === uuid && c.match)?.match;
        if (known) {
          account.id = known.id;
          account.label = known.label;
        }
      }
      if (ids.has(account.id) || (uuid && uuids.has(uuid))) continue;
      ids.add(account.id);
      if (uuid) uuids.add(uuid);
      if (active && (active.account.id === account.id || (uuid && active.uuid === uuid))) account.active = true;
      accounts.push(account);
    }
    const observedAt = accounts[0]?.observedAt ?? null;
    for (const { id, label, ccSwitchLocalIdHash } of claudeAccounts) {
      if (!ids.has(id)) accounts.push({
        id, label, active: false, plan: null, source: ccSwitchLocalIdHash ? "ccs-cache" : "claude-cache",
        status: "unavailable", observedAt: null, stale: false, windows: [], message: "暂无本地额度缓存",
      });
    }
    const order = new Map(claudeAccounts.map((a, i) => [a.id, i]));
    accounts.sort((a, b) => (order.get(a.id) ?? order.size) - (order.get(b.id) ?? order.size));
    const stale = Boolean(observedAt && !accounts.some((a) => a.status === "ok"));
    return {
      provider: "claude", configured: accounts.length > 0, status: !observedAt ? "unavailable" : stale ? "stale" : "ok",
      observedAt, stale, message: observedAt ? null : "暂无本地额度缓存", accounts,
    };
  }

  refresh() {
    const snapshot = this.getSnapshot();
    return { ok: !snapshot.configured || Boolean(snapshot.observedAt), error: snapshot.configured ? snapshot.message : null };
  }

  getStatus(now) { return this.getSnapshot({ now }); }
  hasConfiguredOrDetected() { return this.getSnapshot().configured; }
}
