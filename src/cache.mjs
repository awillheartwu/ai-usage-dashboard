import fs from "node:fs";
import path from "node:path";

export function createTtlCache({ ttlMs = 4000, now = Date.now } = {}) {
  const entries = new Map();
  return {
    get(key) {
      const entry = entries.get(key);
      if (!entry) return undefined;
      if (entry.expiresAt <= now()) {
        entries.delete(key);
        return undefined;
      }
      return entry.value;
    },
    set(key, value, customTtlMs = ttlMs) {
      entries.set(key, { value, expiresAt: now() + customTtlMs });
      return value;
    },
    delete(key) {
      entries.delete(key);
    },
    clear() {
      entries.clear();
    },
  };
}

export function readJsonSnapshot(filePath) {
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch {
    return null;
  }
}

export function writeJsonSnapshot(filePath, value) {
  try {
    fs.mkdirSync(path.dirname(filePath), { recursive: true, mode: 0o700 });
    const tempPath = `${filePath}.${process.pid}.tmp`;
    fs.writeFileSync(tempPath, JSON.stringify(value, null, 2), { mode: 0o600 });
    fs.renameSync(tempPath, filePath);
    return true;
  } catch {
    return false;
  }
}

export function toMs(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim()) {
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

export function isStale(observedAt, now = Date.now(), maxAgeMs = 30 * 60 * 1000) {
  const ms = toMs(observedAt);
  if (ms === null) return true;
  return now - ms > maxAgeMs;
}
