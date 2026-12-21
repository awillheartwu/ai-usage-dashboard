import fs from "node:fs";
import { emptySummary, makeAntigravityModelRow, makeAntigravitySummary } from "../normalize.mjs";

const REQUIRED_COLUMNS = [
  "app_type",
  "created_at",
  "model",
  "request_model",
  "input_tokens",
  "output_tokens",
  "cache_read_tokens",
  "cache_creation_tokens",
  "total_cost_usd",
  "latency_ms",
  "first_token_ms",
  "status_code",
  "session_id",
];

let DatabaseSync;
const originalEmitWarning = process.emitWarning;
process.emitWarning = function filteredEmitWarning(warning, ...args) {
  if (String(warning).includes("SQLite is an experimental feature")) return;
  return originalEmitWarning.call(process, warning, ...args);
};
try {
  ({ DatabaseSync } = await import("node:sqlite"));
} finally {
  process.emitWarning = originalEmitWarning;
}

function isoFromMs(value) {
  return Number.isFinite(value) ? new Date(value).toISOString() : null;
}

function friendlyError(error) {
  const message = String(error?.message || "");
  if (message.includes("CC Switch 数据库不存在")) return "CC Switch 数据库不存在";
  if (message.includes("proxy_request_logs")) return "CC Switch 数据库结构不兼容";
  if (message.includes("SQLITE")) return "CC Switch 反重力日志暂不可用";
  return "CC Switch 反重力日志暂不可用";
}

export class AntigravityUsageSource {
  constructor(config, { accounts = null } = {}) {
    this.dbPath = config.ccSwitchDb;
    this.accounts = accounts;
    this.db = null;
  }

  #open() {
    if (this.db) return this.db;
    if (!fs.existsSync(this.dbPath)) {
      throw new Error("CC Switch 数据库不存在");
    }
    const db = new DatabaseSync(this.dbPath, { readOnly: true });
    try {
      const table = db
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'proxy_request_logs'")
        .get();
      if (!table) throw new Error("CC Switch 缺少 proxy_request_logs 表");
      const columns = new Set(
        db.prepare("PRAGMA table_info(proxy_request_logs)").all().map((row) => row.name),
      );
      const missing = REQUIRED_COLUMNS.filter((column) => !columns.has(column));
      if (missing.length) {
        throw new Error("CC Switch proxy_request_logs 结构不兼容");
      }
      this.db = db;
      return db;
    } catch (error) {
      db.close();
      throw error;
    }
  }

  #closeBrokenDatabase() {
    if (this.db) {
      try {
        this.db.close();
      } catch {
        /* ignore */
      }
      this.db = null;
    }
  }

  #all(sql, params) {
    try {
      const db = this.#open();
      return db.prepare(sql).all(...params);
    } catch (error) {
      this.#closeBrokenDatabase();
      throw error;
    }
  }

  #get(sql, params) {
    try {
      const db = this.#open();
      return db.prepare(sql).get(...params);
    } catch (error) {
      this.#closeBrokenDatabase();
      throw error;
    }
  }

  #where(rangeWindow, providerFilter, accountFilter = "all", now = Date.now()) {
    if (providerFilter !== "all" && providerFilter !== "antigravity") return null;
    const clauses = ["app_type = ?"];
    const params = ["agy"];
    if (rangeWindow.since !== null && rangeWindow.since !== undefined) {
      clauses.push("created_at >= ?");
      params.push(Math.floor(rangeWindow.since / 1000));
    }
    if (rangeWindow.until !== null && rangeWindow.until !== undefined) {
      clauses.push("created_at <= ?");
      params.push(Math.floor(rangeWindow.until / 1000));
    }
    if (
      this.accounts?.hasConfiguredAccounts &&
      accountFilter &&
      accountFilter !== "all"
    ) {
      const sessionIds = this.accounts.getSessionIdsForAccount(accountFilter, now);
      if (sessionIds !== null) {
        if (sessionIds.length === 0) return { empty: true };
        clauses.push(`session_id IN (${sessionIds.map(() => "?").join(",")})`);
        params.push(...sessionIds);
      }
    }
    return { sql: clauses.join(" AND "), params };
  }

  getSummary(rangeWindow, providerFilter, accountFilter = "all", now = Date.now()) {
    const where = this.#where(rangeWindow, providerFilter, accountFilter, now);
    if (!where || where.empty) {
      return { summary: emptySummary(), latestAt: null };
    }
    try {
      const row = this.#get(
        `SELECT
          COUNT(*) AS requests,
          COALESCE(SUM(CASE WHEN status_code BETWEEN 200 AND 299 THEN 1 ELSE 0 END), 0) AS measured_requests,
          COALESCE(SUM(input_tokens), 0) AS uncached_input,
          COALESCE(SUM(cache_read_tokens), 0) AS cached_input,
          COALESCE(SUM(cache_creation_tokens), 0) AS cache_write,
          COALESCE(SUM(output_tokens), 0) AS output_tokens,
          COALESCE(SUM(CAST(total_cost_usd AS REAL)), 0) AS cost,
          COALESCE(SUM(CASE WHEN CAST(total_cost_usd AS REAL) > 0 THEN 1 ELSE 0 END), 0) AS priced,
          COALESCE(SUM(CASE WHEN CAST(total_cost_usd AS REAL) <= 0 THEN 1 ELSE 0 END), 0) AS unpriced,
          MAX(created_at) AS last_at
        FROM proxy_request_logs
        WHERE ${where.sql}`,
        where.params,
      );
      return {
        summary: makeAntigravitySummary(row),
        latestAt: row?.last_at ? Number(row.last_at) * 1000 : null,
      };
    } catch (error) {
      return {
        summary: emptySummary(),
        latestAt: null,
        error: friendlyError(error),
      };
    }
  }

  getModels(rangeWindow, providerFilter, accountFilter = "all", now = Date.now()) {
    const where = this.#where(rangeWindow, providerFilter, accountFilter, now);
    if (!where || where.empty) return { models: [], error: null };
    try {
      const rows = this.#all(
        `SELECT
          COALESCE(NULLIF(model, ''), NULLIF(request_model, ''), '-') AS model,
          COUNT(*) AS requests,
          COALESCE(SUM(CASE WHEN status_code BETWEEN 200 AND 299 THEN 1 ELSE 0 END), 0) AS measured_requests,
          COALESCE(SUM(input_tokens), 0) AS uncached_input,
          COALESCE(SUM(cache_read_tokens), 0) AS cached_input,
          COALESCE(SUM(cache_creation_tokens), 0) AS cache_write,
          COALESCE(SUM(output_tokens), 0) AS output_tokens,
          COALESCE(SUM(CAST(total_cost_usd AS REAL)), 0) AS cost,
          COALESCE(SUM(CASE WHEN CAST(total_cost_usd AS REAL) > 0 THEN 1 ELSE 0 END), 0) AS priced,
          COALESCE(SUM(CASE WHEN CAST(total_cost_usd AS REAL) <= 0 THEN 1 ELSE 0 END), 0) AS unpriced
        FROM proxy_request_logs
        WHERE ${where.sql}
        GROUP BY model
        ORDER BY requests DESC, model ASC`,
        where.params,
      );
      return { models: rows.map(makeAntigravityModelRow), error: null };
    } catch (error) {
      return { models: [], error: friendlyError(error) };
    }
  }

  queryRequests({
    rangeWindow,
    providerFilter,
    accountFilter = "all",
    limit,
    offset = 0,
    now = Date.now(),
  }) {
    const where = this.#where(rangeWindow, providerFilter, accountFilter, now);
    if (!where) return { total: 0, entries: [], error: null };
    if (where.empty) return { total: 0, entries: [], error: null };
    try {
      const countRow = this.#get(
        `SELECT COUNT(*) AS total FROM proxy_request_logs WHERE ${where.sql}`,
        where.params,
      );
      const rows = this.#all(
        `SELECT
          created_at,
          session_id,
          COALESCE(NULLIF(model, ''), NULLIF(request_model, ''), '-') AS model,
          input_tokens,
          cache_read_tokens,
          cache_creation_tokens,
          output_tokens,
          latency_ms,
          first_token_ms,
          status_code,
          total_cost_usd
        FROM proxy_request_logs
        WHERE ${where.sql}
        ORDER BY created_at DESC, rowid DESC
        LIMIT ? OFFSET ?`,
        [...where.params, limit, offset],
      );
      const sessionMap = this.accounts?.hasConfiguredAccounts
        ? this.accounts.getSessionAccountMap(now)
        : null;
      const entries = rows.map((row) => {
        const uncached = Number(row.input_tokens) || 0;
        const cached = Number(row.cache_read_tokens) || 0;
        const cacheWrite = Number(row.cache_creation_tokens) || 0;
        const cost = Number(row.total_cost_usd);
        const accountId = sessionMap
          ? (sessionMap.get(row.session_id) || "unknown")
          : null;
        return {
          source: "cc-switch",
          upstreamProvider: "agy",
          provider: "antigravity",
          accountId,
          accountLabel: accountId ? this.accounts.labelFor(accountId) : null,
          model: row.model || "-",
          ts: Number(row.created_at) * 1000,
          statusCode: row.status_code === null ? null : Number(row.status_code),
          durationMs: row.latency_ms === null ? null : Number(row.latency_ms),
          firstOutputMs: row.first_token_ms === null ? null : Number(row.first_token_ms),
          inputTokens: uncached + cached + cacheWrite,
          hitTokens: cached,
          missTokens: uncached + cacheWrite,
          cacheCreationTokens: cacheWrite,
          outputTokens: Number(row.output_tokens) || 0,
          reasoningTokens: null,
          estimatedCostUsd: Number.isFinite(cost) ? cost : null,
        };
      });
      return {
        total: Number(countRow?.total) || 0,
        entries,
        error: null,
      };
    } catch (error) {
      return { total: 0, entries: [], error: friendlyError(error) };
    }
  }

  getStatus() {
    try {
      const row = this.#get(
        "SELECT COUNT(*) AS total, MAX(created_at) AS last_at FROM proxy_request_logs WHERE app_type = 'agy'",
        [],
      );
      return {
        status: "ok",
        totalRows: Number(row?.total) || 0,
        updatedAt: row?.last_at ? isoFromMs(Number(row.last_at) * 1000) : null,
        complete: true,
        message: null,
      };
    } catch (error) {
      return {
        status: "unavailable",
        totalRows: 0,
        updatedAt: null,
        complete: false,
        message: friendlyError(error),
      };
    }
  }

  close() {
    this.#closeBrokenDatabase();
  }
}
