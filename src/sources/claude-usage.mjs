import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { safeClaudeName } from "../config.mjs";
import { emptySummary } from "../normalize.mjs";

// Per million tokens, matching UsageCore's built-in family estimates.
const prices = [
  [/^claude-opus-(4-[56]|5-6)/, 15, 1.5, 18.75, 75],
  [/^claude-sonnet-(4-[56]|5-6)/, 3, 0.3, 3.75, 15],
  [/^claude-haiku-(4-5|5-5)/, 0.8, 0.08, 1, 4],
  [/^deepseek-(chat|reasoner)/, 0.28, 0.028, 0, 0.42],
  [/^gpt-5\.4/, 2.5, 0.25, 0, 15],
  [/^gpt-5\.[23]-codex/, 1.75, 0.175, 0, 14],
  [/^gpt-5/, 1.25, 0.125, 0, 10],
  [/^(gpt-4\.1|o3)/, 2, 0.5, 0, 8],
  [/^o4-mini/, 1.1, 0.275, 0, 4.4],
];

function modelTail(model) {
  const lower = String(model ?? "").toLowerCase();
  const slash = lower.lastIndexOf("/");
  return slash >= 0 ? lower.slice(slash + 1) : lower;
}

function providerFor(model) {
  const lower = String(model ?? "").toLowerCase();
  const base = modelTail(lower);
  if (lower.includes("deepseek") || /(?:^|[^a-z0-9])ds4(?:$|[^a-z0-9])/.test(base)) return "deepseek";
  if (/^(gpt-|o1-|o3(?:-|$)|o4-)/.test(base)) return "codex";
  return "claude";
}

function buildDedupeIndex(entries) {
  if (!Array.isArray(entries) || !entries.length) return null;
  const index = new Map();
  for (const item of entries) {
    if (!item || item.inputTokens == null || item.outputTokens == null || !Number.isFinite(item.ts)) continue;
    const key = `${item.provider}|${modelTail(item.model)}|${item.inputTokens}|${item.outputTokens}`;
    if (!index.has(key)) index.set(key, []);
    index.get(key).push({
      ts: item.ts,
      radius: 120000 + (Number.isFinite(item.durationMs) && item.durationMs > 0 ? item.durationMs : 0),
      used: false,
    });
  }
  return index.size ? index : null;
}

function matchesOpenCodex(entry, index) {
  if (!index) return false;
  const key = `${entry.provider}|${modelTail(entry.model)}|${entry.inputTokens}|${entry.outputTokens}`;
  const candidates = index.get(key);
  if (!candidates) return false;
  let best = null;
  let bestDiff = Infinity;
  for (const c of candidates) {
    if (c.used) continue;
    const diff = Math.abs(entry.ts - c.ts);
    if (diff <= c.radius && diff < bestDiff) {
      best = c;
      bestDiff = diff;
    }
  }
  if (!best) return false;
  best.used = true;
  return true;
}

const hash = (value) => createHash("sha256").update(value).digest("hex");
const nonempty = (value) => typeof value === "string" && value.length > 0;

function consume(buffer, fallback, events) {
  let row;
  try { row = JSON.parse(buffer.toString("utf8")); } catch { return; }
  if (row?.type !== "assistant" || typeof row.timestamp !== "string") return;
  const { id, model, usage } = row.message ?? {};
  const ts = Date.parse(row.timestamp);
  if (!usage || !Number.isFinite(ts) || typeof model !== "string" ||
      !/^(?:[a-zA-Z0-9_.-]+\/)?[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/.test(model) ||
      !model.split("/").every(safeClaudeName)) return;
  const plain = usage.input_tokens ?? 0, hit = usage.cache_read_input_tokens ?? 0;
  const write = usage.cache_creation_input_tokens ?? 0, output = usage.output_tokens ?? 0;
  if (![plain, hit, write, output].every((n) => Number.isInteger(n) && n >= 0 && n <= 2147483647)) return;
  const input = plain + hit + write;
  if (!input && !output) return;
  const session = hash(nonempty(row.sessionId) ? row.sessionId : fallback);
  const key = [id, row.requestId].find(nonempty) ?? [row.timestamp, plain, hit, write, output].join("|");
  const eventId = hash(["claude-msg-v1", session, key].join("|"));
  const prev = events.get(eventId);
  if (prev && (prev.outputTokens > output || (prev.outputTokens === output && prev.inputTokens >= input))) return;
  const price = prices.find(([pattern]) => pattern.test(modelTail(model)));
  const provider = providerFor(model);
  events.set(eventId, {
    source: "claude-usage", provider, upstreamProvider: provider, ts, model,
    inputTokens: input, hitTokens: hit, missTokens: plain + write, cacheCreationTokens: write,
    outputTokens: output, reasoningTokens: null, durationMs: null, firstOutputMs: null, statusCode: null,
    estimatedCostUsd: price ? (plain * price[1] + hit * price[2] + write * price[3] + output * price[4]) / 1e6 : null,
  });
}

function scanFile(file, previous) {
  const { ino, dev, size, mtimeMs } = fs.lstatSync(file);
  const same = previous && ino === previous.ino && dev === previous.dev;
  if (same && size === previous.size && mtimeMs === previous.mtimeMs) return previous;
  const fd = fs.openSync(file, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
  try {
    const boundary = (offset) => {
      const bytes = Buffer.alloc(Math.min(4096, offset));
      fs.readSync(fd, bytes, 0, bytes.length, offset - bytes.length);
      return hash(bytes);
    };
    const append = same && size > previous.size && boundary(previous.offset) === previous.boundary;
    const events = append ? previous.events : new Map();
    const fallback = path.basename(file, ".jsonl");
    const chunk = Buffer.allocUnsafe(65536);
    let offset = append ? previous.offset : 0;
    let pieces = [], length = 0;
    // Never cache an unfinished line, which may contain arbitrary user data.
    for (let pos = offset; pos < size;) {
      const count = fs.readSync(fd, chunk, 0, Math.min(size - pos, chunk.length), pos);
      if (!count) break;
      const bytes = chunk.subarray(0, count);
      for (let start = 0; start < count;) {
        const newline = bytes.indexOf(10, start);
        const end = newline < 0 ? count : newline;
        length += end - start;
        if (length <= 8 * 1024 * 1024) {
          const part = bytes.subarray(start, end);
          if (newline < 0) pieces.push(Buffer.from(part));
          else consume(pieces.length ? Buffer.concat([...pieces, part]) : part, fallback, events);
        }
        if (newline < 0) break;
        start = newline + 1;
        offset = pos + start;
        pieces = [];
        length = 0;
      }
      pos += count;
    }
    return { ino, dev, size, mtimeMs, offset, boundary: boundary(offset), events };
  } finally { fs.closeSync(fd); }
}

function add(summary, event) {
  summary.requests++;
  summary.measuredRequests++;
  for (const key of ["inputTokens", "hitTokens", "missTokens", "outputTokens"]) summary[key] += event[key];
  summary.cachedInputTokens += event.hitTokens;
  summary.cacheCreationInputTokens += event.cacheCreationTokens;
  summary.hitRate = summary.inputTokens ? 100 * summary.hitTokens / summary.inputTokens : null;
  if (event.estimatedCostUsd == null) summary.unpricedRequests++;
  else {
    summary.pricedRequests++;
    summary.estimatedCostUsd = (summary.estimatedCostUsd ?? 0) + event.estimatedCostUsd;
  }
}

export class ClaudeUsageSource {
  #files = new Map();
  #entries = [];
  #status;
  #view;
  constructor(config) { this.root = config.claudeProjectsDir; }

  invalidate() { this.#view = null; this.#status = null; }

  #scan() {
    const next = new Map();
    let present = false, error = false, latest = 0, changed = false;
    const visit = (dir) => {
      for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
        const file = path.join(dir, item.name);
        try {
          if (item.isDirectory()) visit(file);
          if (!item.isFile() || !item.name.endsWith(".jsonl")) continue;
          const old = this.#files.get(file);
          const data = scanFile(file, old);
          if (data !== old) changed = true;
          next.set(file, data);
          latest = Math.max(latest, data.mtimeMs);
        } catch { error = true; }
      }
    };
    try {
      present = Boolean(this.root && fs.lstatSync(this.root).isDirectory());
      if (present) visit(this.root);
    } catch (err) { error = err.code !== "ENOENT"; }
    if (changed || next.size !== this.#files.size) {
      const events = new Map();
      for (const data of next.values()) {
        for (const [id, event] of data.events) {
          const old = events.get(id);
          if (!old || event.outputTokens > old.outputTokens ||
              (event.outputTokens === old.outputTokens && event.inputTokens > old.inputTokens)) events.set(id, event);
        }
      }
      this.#entries = [...events.values()].sort((a, b) => b.ts - a.ts);
    }
    this.#files = next;
    this.#status = {
      present, status: error ? "degraded" : present ? "ok" : "unavailable",
      updatedAt: latest ? new Date(latest).toISOString() : null,
      message: error ? "部分 Claude Code 会话读取失败" : null,
    };
  }

  #select(window, provider, now, excludeEntries = null) {
    this.#scan();
    const dedupe = buildDedupeIndex(excludeEntries);
    const summary = emptySummary(), groups = new Map(), providerGroups = new Map(), entries = [];
    for (const e of this.#entries) {
      if (provider !== "all" && e.provider !== provider) continue;
      if ((window.since != null && e.ts < window.since) || (window.until != null && e.ts > window.until)) continue;
      if (matchesOpenCodex(e, dedupe)) continue;
      entries.push(e);
      const key = e.provider + "/" + e.model;
      if (!groups.has(key)) groups.set(key, { provider: e.provider, model: e.model, ...emptySummary() });
      add(groups.get(key), e);
      if (!providerGroups.has(e.provider)) providerGroups.set(e.provider, { provider: e.provider, ...emptySummary() });
      add(providerGroups.get(e.provider), e);
      add(summary, e);
    }
    const result = {
      window, provider, now, summary, entries,
      models: [...groups.values()],
      providers: [...providerGroups.values()],
      error: this.#status.message,
    };
    if (!excludeEntries) this.#view = result;
    return result;
  }

  getUsageView(window, provider = "all", now = Date.now(), { excludeEntries = null } = {}) {
    return this.#select(window, provider, now, excludeEntries);
  }

  getSummary(window, provider = "all", now = Date.now(), { excludeEntries = null } = {}) {
    const { summary, error } = this.#select(window, provider, now, excludeEntries);
    return { summary, error };
  }

  getModels(window, provider = "all", now = Date.now(), { excludeEntries = null } = {}) {
    const v = !excludeEntries ? this.#view : null;
    const { models, error } = v && v.window === window && v.provider === provider && v.now === now
      ? v : this.#select(window, provider, now, excludeEntries);
    return { models, error };
  }

  queryRequests({ rangeWindow, providerFilter = "all", limit = 50, offset = 0, now = Date.now(), excludeEntries = null }) {
    const { entries, error } = this.#select(rangeWindow, providerFilter, now, excludeEntries);
    return { entries: entries.slice(offset, offset + limit), total: entries.length, error };
  }

  getStatus() { if (!this.#status) this.#scan(); return this.#status; }
  hasData() { this.getStatus(); return this.#entries.length > 0; }
}
