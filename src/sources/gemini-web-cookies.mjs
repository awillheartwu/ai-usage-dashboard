import { execFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const CHROME_EPOCH_OFFSET_MS = 11644473600000n;
const CHROME_SAFE_STORAGE_SERVICE = "Chrome Safe Storage";
const CHROME_SAFE_STORAGE_ACCOUNT = "Chrome";
const CHROME_SALT = "saltysalt";
const CHROME_PBKDF2_ITERATIONS = 1003;
const SAFE_PROFILE_NAME = /^[A-Za-z0-9][A-Za-z0-9 ._-]*$/;

export class GeminiWebCookieError extends Error {
  constructor(message) {
    super(message);
    this.name = "GeminiWebCookieError";
  }
}

export function parseManualCookieHeader(raw) {
  if (typeof raw !== "string") return "";
  let value = raw.trim();
  if (!value) return "";
  value = value.replace(/^cookie\s*:\s*/i, "");
  return value.replace(/[\r\n]+/g, " ").replace(/\s{2,}/g, " ").trim();
}

export function deriveChromeSafeStorageKey(password) {
  return crypto.pbkdf2Sync(String(password ?? ""), CHROME_SALT, CHROME_PBKDF2_ITERATIONS, 16, "sha1");
}

export function domainMatchesCookie(host, cookieHost) {
  const target = String(host || "").toLowerCase();
  const cookieDomain = String(cookieHost || "").toLowerCase();
  if (!target || !cookieDomain) return false;
  if (cookieDomain.startsWith(".")) {
    const bare = cookieDomain.slice(1);
    return target === bare || target.endsWith(cookieDomain);
  }
  return target === cookieDomain;
}

export function pathMatchesCookie(requestPath, cookiePath) {
  const request = String(requestPath || "/");
  const cookie = String(cookiePath || "/");
  if (cookie === "/" || request === cookie) return true;
  if (!request.startsWith(cookie)) return false;
  return cookie.endsWith("/") || request.charAt(cookie.length) === "/";
}

export function decryptChromeCookieValue(encryptedValue, { hostKey, databaseVersion = 0, key } = {}) {
  if (!encryptedValue || !key) return null;
  const encrypted = Buffer.isBuffer(encryptedValue)
    ? encryptedValue
    : Buffer.from(encryptedValue instanceof Uint8Array ? encryptedValue : []);
  if (encrypted.length <= 3 || encrypted.subarray(0, 3).toString("utf8") !== "v10") return null;
  try {
    const decipher = crypto.createDecipheriv("aes-128-cbc", key, Buffer.alloc(16, 0x20));
    let plain = Buffer.concat([decipher.update(encrypted.subarray(3)), decipher.final()]);
    if (Number(databaseVersion) >= 24) {
      const expected = crypto.createHash("sha256").update(String(hostKey || "")).digest();
      if (plain.length < expected.length || !plain.subarray(0, expected.length).equals(expected)) return null;
      plain = plain.subarray(expected.length);
    }
    return plain.toString("utf8");
  } catch {
    return null;
  }
}

function expiresInChromeEpoch(value) {
  if (value === null || value === undefined || value === "") return 0n;
  try {
    return BigInt(value);
  } catch {
    return 0n;
  }
}

export function buildCookieHeaderFromRows({
  rows,
  host,
  path: requestPath = "/",
  databaseVersion = 0,
  key = null,
  now = Date.now(),
} = {}) {
  if (!Array.isArray(rows) || !host) return "";
  const nowChrome = (BigInt(Math.trunc(Number(now))) + CHROME_EPOCH_OFFSET_MS) * 1000n;
  const selected = new Map();
  for (const row of rows) {
    if (!row || !row.name) continue;
    const hostKey = String(row.host_key || "");
    if (!domainMatchesCookie(host, hostKey)) continue;
    if (!pathMatchesCookie(requestPath, row.path || "/")) continue;
    const expires = expiresInChromeEpoch(row.expires_utc);
    if (expires > 0n && expires < nowChrome) continue;
    let value = typeof row.value === "string" && row.value ? row.value : "";
    if (!value && row.encrypted_value && key) {
      value = decryptChromeCookieValue(row.encrypted_value, {
        hostKey,
        databaseVersion,
        key,
      }) || "";
    }
    if (!value) continue;
    const score = (hostKey.startsWith(".") ? 0 : 1000) + hostKey.length * 10 + String(row.path || "/").length;
    const previous = selected.get(row.name);
    if (!previous || score > previous.score) {
      selected.set(row.name, { value, score });
    }
  }
  return [...selected.entries()]
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([name, entry]) => name + "=" + entry.value)
    .join("; ");
}

export function resolveChromeCookiesDb({
  profile = "Default",
  home = os.homedir(),
  platform = process.platform,
  explicitPath = null,
} = {}) {
  if (explicitPath) return explicitPath;
  const safeProfile = String(profile || "Default").trim() || "Default";
  if (!SAFE_PROFILE_NAME.test(safeProfile) || safeProfile.includes("..")) {
    throw new GeminiWebCookieError("Chrome profile 名称无效");
  }
  if (platform === "darwin") {
    return path.join(home, "Library", "Application Support", "Google", "Chrome", safeProfile, "Cookies");
  }
  if (platform === "linux") {
    return path.join(home, ".config", "google-chrome", safeProfile, "Cookies");
  }
  return null;
}

export function readChromeSafeStoragePassword({
  timeoutMs = 20000,
  execFileImpl = execFile,
} = {}) {
  return new Promise((resolve, reject) => {
    let settled = false;
    function finish(fn, value) {
      if (settled) return;
      settled = true;
      fn(value);
    }
    try {
      execFileImpl(
        "security",
        ["find-generic-password", "-w", "-s", CHROME_SAFE_STORAGE_SERVICE, "-a", CHROME_SAFE_STORAGE_ACCOUNT],
        { encoding: "utf8", timeout: timeoutMs, maxBuffer: 64 * 1024, windowsHide: true },
        (error, stdout) => {
          if (error) {
            if (error.killed || error.signal || error.code === "ETIMEDOUT") {
              finish(reject, new GeminiWebCookieError("读取 Chrome Safe Storage 钥匙串超时，请允许访问后重试"));
            } else if (error.code === 44) {
              finish(reject, new GeminiWebCookieError("未找到 Chrome Safe Storage 钥匙串项"));
            } else {
              finish(reject, new GeminiWebCookieError("无法读取 Chrome Safe Storage 钥匙串"));
            }
            return;
          }
          const password = String(stdout || "").replace(/[\r\n]+$/, "");
          if (!password) {
            finish(reject, new GeminiWebCookieError("Chrome Safe Storage 钥匙串内容为空"));
            return;
          }
          finish(resolve, password);
        },
      );
    } catch {
      finish(reject, new GeminiWebCookieError("无法读取 Chrome Safe Storage 钥匙串"));
    }
  });
}

export function createChromeCookieProvider({
  cookiesDb = null,
  profile = "Default",
  home = os.homedir(),
  timeoutMs = 20000,
  keyProvider = null,
  execFileImpl = execFile,
} = {}) {
  let keyPromise = null;

  async function getKey() {
    if (!keyPromise) {
      keyPromise = (async () => {
        const provided = keyProvider
          ? await keyProvider()
          : await readChromeSafeStoragePassword({ timeoutMs, execFileImpl });
        if (Buffer.isBuffer(provided) && provided.length === 16) return provided;
        const password = String(provided ?? "");
        if (!password) throw new GeminiWebCookieError("Chrome Safe Storage 钥匙串内容为空");
        return deriveChromeSafeStorageKey(password);
      })().catch((error) => {
        keyPromise = null;
        throw error;
      });
    }
    return keyPromise;
  }

  async function getCookieHeader({ url, now = Date.now() } = {}) {
    let parsed;
    try {
      parsed = new URL(url);
    } catch {
      throw new GeminiWebCookieError("Gemini 网页请求地址无效");
    }
    let dbPath;
    try {
      dbPath = cookiesDb || resolveChromeCookiesDb({ profile, home });
    } catch (error) {
      throw error instanceof GeminiWebCookieError ? error : new GeminiWebCookieError("无法定位 Chrome Cookies 数据库");
    }
    if (!dbPath || !fs.existsSync(dbPath)) {
      throw new GeminiWebCookieError("未找到 Chrome Cookies 数据库");
    }

    let rows;
    let databaseVersion = 0;
    let db = null;
    try {
      const { DatabaseSync } = await import("node:sqlite");
      db = new DatabaseSync(dbPath, { readOnly: true });
      try {
        const meta = db.prepare("SELECT value FROM meta WHERE key = 'version'").get();
        databaseVersion = Number(meta?.value) || 0;
      } catch {
        databaseVersion = 0;
      }
      rows = db.prepare(
        "SELECT host_key, name, path, is_secure, CAST(expires_utc AS TEXT) AS expires_utc, value, encrypted_value FROM cookies",
      ).all();
    } catch {
      throw new GeminiWebCookieError("Chrome Cookies 数据库读取失败");
    } finally {
      try { db?.close(); } catch {}
    }

    const key = await getKey();
    const header = buildCookieHeaderFromRows({
      rows,
      host: parsed.hostname,
      path: parsed.pathname || "/",
      databaseVersion,
      key,
      now,
    });
    if (!header) throw new GeminiWebCookieError("Chrome 中没有找到 Gemini 登录 Cookie");
    return header;
  }

  return { source: "chrome", getCookieHeader };
}

export function createManualCookieProvider(rawHeader) {
  const header = parseManualCookieHeader(rawHeader);
  return {
    source: "manual",
    async getCookieHeader() {
      if (!header) throw new GeminiWebCookieError("未配置 Gemini 网页 Cookie");
      return header;
    },
  };
}

export function createConfiguredCookieProvider(config = {}) {
  if (config.geminiWebCookieSource === "manual") {
    return createManualCookieProvider(config.geminiWebCookieHeader);
  }
  return createChromeCookieProvider({
    cookiesDb: config.geminiWebChromeCookiesDb || null,
    profile: config.geminiWebChromeProfile || "Default",
    timeoutMs: config.geminiWebKeychainTimeoutMs,
  });
}
