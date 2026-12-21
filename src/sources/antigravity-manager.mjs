import fs from "node:fs";
import path from "node:path";
import { isStale } from "../cache.mjs";
import { normalizeAntigravityManagerQuota } from "../normalize.mjs";

const SAFE_ACCOUNT_ID = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

function isSafeManagerAccountId(value) {
  return typeof value === "string"
    && SAFE_ACCOUNT_ID.test(value)
    && !value.includes("..");
}

/**
 * Read-only quota snapshots written by Antigravity Manager.
 *
 * Only whitelisted quota fields are read. Account email, display name, OAuth
 * tokens and device profiles stay out of the returned snapshot.
 */
export class AntigravityManagerQuotaSource {
  constructor(config) {
    this.home = config.antigravityManagerHome;
    this.staleMs = config.managerQuotaStaleMs;
    const accounts = Array.isArray(config.antigravityAccounts)
      ? config.antigravityAccounts
      : [];
    this.mappedAccounts = accounts.filter((account) =>
      isSafeManagerAccountId(account.managerAccountId)
    );
  }

  getSnapshot({ now = Date.now() } = {}) {
    const base = {
      configured: this.mappedAccounts.length > 0,
      status: "unavailable",
      observedAt: null,
      stale: false,
      accounts: {},
      hasData: false,
      message: null,
    };
    if (this.mappedAccounts.length === 0) {
      return { ...base, message: "未配置 Antigravity Manager 账号映射" };
    }

    const accountsDir = path.join(this.home, "accounts");
    const accounts = {};
    let found = 0;
    let staleCount = 0;
    let missingCount = 0;
    let latestObservedAt = null;
    let readError = false;

    for (const account of this.mappedAccounts) {
      const filePath = path.join(accountsDir, `${account.managerAccountId}.json`);
      let raw;
      try {
        raw = JSON.parse(fs.readFileSync(filePath, "utf8"));
      } catch (error) {
        missingCount += 1;
        if (error?.code !== "ENOENT") readError = true;
        accounts[account.id] = {
          status: "unavailable",
          observedAt: null,
          stale: false,
          groups: [],
          message: error?.code === "ENOENT"
            ? "尚未找到 Antigravity Manager 额度快照"
            : "Antigravity Manager 快照读取失败",
        };
        continue;
      }

      if (!raw || typeof raw !== "object" || raw.id !== account.managerAccountId) {
        missingCount += 1;
        accounts[account.id] = {
          status: "unavailable",
          observedAt: null,
          stale: false,
          groups: [],
          message: "Antigravity Manager 快照账号不匹配",
        };
        continue;
      }

      const normalized = normalizeAntigravityManagerQuota(raw.quota);
      if (!normalized) {
        missingCount += 1;
        accounts[account.id] = {
          status: "unavailable",
          observedAt: null,
          stale: false,
          groups: [],
          message: "Antigravity Manager 尚无可用额度快照",
        };
        continue;
      }

      const stale = isStale(normalized.observedAt, now, this.staleMs);
      accounts[account.id] = {
        status: "ok",
        observedAt: normalized.observedAt,
        stale,
        groups: normalized.groups,
        message: stale ? "Antigravity Manager 快照较旧" : null,
      };
      found += 1;
      if (stale) staleCount += 1;
      if (
        latestObservedAt === null
        || Date.parse(normalized.observedAt) > Date.parse(latestObservedAt)
      ) {
        latestObservedAt = normalized.observedAt;
      }
    }

    let status = "unavailable";
    let message = null;
    if (found > 0) {
      if (staleCount === found) {
        status = "stale";
        message = "Antigravity Manager 快照较旧";
      } else if (missingCount > 0 || staleCount > 0) {
        status = "degraded";
        message = readError
          ? "部分 Antigravity Manager 快照读取失败"
          : (missingCount > 0
            ? `有 ${missingCount} 个账号尚无 Antigravity Manager 额度快照`
            : "部分 Antigravity Manager 快照较旧");
      } else {
        status = "ok";
      }
    } else {
      message = readError
        ? "Antigravity Manager 快照读取失败"
        : (fs.existsSync(this.home)
          ? "Antigravity Manager 尚无可用额度快照"
          : "未找到 Antigravity Manager 数据目录");
    }

    return {
      configured: true,
      status,
      observedAt: latestObservedAt,
      stale: found > 0 && staleCount === found,
      accounts,
      hasData: found > 0,
      message,
    };
  }
}
