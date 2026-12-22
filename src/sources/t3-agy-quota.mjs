import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { normalizeAgyUsageJson } from "../normalize.mjs";

const run = promisify(execFile);
const digest = (email) => createHash("sha256").update(email.trim().toLowerCase()).digest("hex");
const tokenName = "antigravity-oauth-token";

function discover(config) {
  const root = path.join(config.t3UserdataDir, "providers", "antigravity");
  const sources = new Map();
  if (!fs.existsSync(root)) return sources;
  for (const id of fs.readdirSync(root)) {
    if (!/^[a-f0-9]{64}$/.test(id)) continue;
    const source = path.join(root, id, "antigravity-acp", tokenName);
    try {
      if (fs.realpathSync(source) !== path.join(fs.realpathSync(root), id, "antigravity-acp", tokenName)
          || !fs.statSync(source).isFile()) continue;
      const hash = digest(JSON.parse(fs.readFileSync(source, "utf8")).id_token_email);
      // Never guess between multiple profiles logged into the same account.
      sources.set(hash, sources.has(hash) ? null : source);
    } catch { /* Missing login or incomplete profile. */ }
  }
  return sources;
}

async function query(config, source, hash, signal) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "aiusage-agy-"));
  const cleanup = () => fs.rmSync(tmp, { recursive: true, force: true });
  process.once("exit", cleanup);
  try {
    const dir = path.join(tmp, ".gemini", "antigravity-cli");
    const log = path.join(tmp, "usage.log");
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const data = fs.readFileSync(source);
    if (digest(JSON.parse(data).id_token_email) !== hash) throw new Error("identity changed");
    fs.writeFileSync(path.join(dir, tokenName), data, { mode: 0o600, flag: "wx" });
    const env = {
      HOME: tmp, USERPROFILE: tmp, TMPDIR: tmp, PATH: process.env.PATH,
      AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1", AGY_ACP_FORCE_FILE_STORAGE: "1",
      AGY_CLI_DISABLE_AUTO_UPDATE: "true", SSH_CONNECTION: "127.0.0.1 0 127.0.0.1 0",
      BROWSER: "/usr/bin/false",
    };
    const { stdout } = await run(config.agyBin, ["--log-file", log, "usage", "--json"], {
      env, cwd: tmp, signal, timeout: config.agyTimeoutMs, killSignal: "SIGKILL", maxBuffer: 262144,
    });
    const identities = new Set(Array.from(
      fs.readFileSync(log, "utf8").matchAll(/applyAuthResult:\s*email=([^,\s]+)/g),
      (match) => digest(match[1]),
    ));
    if (identities.size !== 1 || !identities.has(hash) || !fs.readFileSync(source).equals(data)) {
      throw new Error("identity changed");
    }
    return normalizeAgyUsageJson(JSON.parse(stdout));
  } finally {
    process.off("exit", cleanup);
    cleanup();
  }
}

export async function queryT3Accounts(config, signal) {
  const accounts = config.antigravityAccounts.filter((a) => a.emailHash);
  if (!accounts.length) return null;
  const sources = discover(config);
  const results = [];
  for (const { id, emailHash } of accounts) {
    signal.throwIfAborted();
    if (!sources.has(emailHash)) continue;
    const source = sources.get(emailHash);
    try {
      if (!source || accounts.filter((a) => a.emailHash === emailHash).length !== 1) {
        throw new Error("ambiguous");
      }
      results.push({ id, ...await query(config, source, emailHash, signal) });
    } catch {
      signal.throwIfAborted();
      results.push({ id, message: "T3 查询失败，请检查登录和账号映射" });
    }
  }
  return results.length ? results : null;
}
