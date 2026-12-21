import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { parseProviderFilter, parseRange } from "./config.mjs";

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]"]);

const MIME = Object.freeze({
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".json": "application/json; charset=utf-8",
});

const SECURITY_HEADERS = Object.freeze({
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
  "X-Frame-Options": "DENY",
  "Content-Security-Policy":
    "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'",
  "Cache-Control": "no-store",
});

function normalizeConfiguredHost(host) {
  if (!host || host === "0.0.0.0" || host === "::") return null;
  const trimmed = String(host).trim().toLowerCase();
  if (trimmed.includes(":") && !trimmed.startsWith("[")) return `[${trimmed}]`;
  return trimmed;
}

function normalizeHostEntry(host) {
  const trimmed = String(host ?? "").trim().toLowerCase();
  if (!trimmed) return null;
  if (trimmed.startsWith("[") && trimmed.endsWith("]")) return trimmed;
  if (trimmed.includes(":")) return `[${trimmed}]`;
  return trimmed;
}

function localInterfaceHosts() {
  const hosts = new Set();
  let interfaces;
  try {
    interfaces = os.networkInterfaces();
  } catch {
    return hosts;
  }
  for (const addresses of Object.values(interfaces)) {
    for (const address of addresses || []) {
      if (address.internal || !address.address) continue;
      const clean = String(address.address).split("%")[0];
      if (clean.toLowerCase().startsWith("fe80:")) continue;
      const normalized = address.family === "IPv6" || clean.includes(":")
        ? `[${clean}]`
        : clean;
      hosts.add(normalized.toLowerCase());
    }
  }
  return hosts;
}

export function isAllowedHost(hostHeader, localPort, configuredHost, allowedHosts = []) {
  const header = String(hostHeader ?? "").trim().toLowerCase();
  if (!header) return false;
  const port = Number(localPort);
  const hosts = new Set(LOOPBACK_HOSTS);
  const rawConfiguredHost = String(configuredHost ?? "").trim().toLowerCase();
  const wildcardHost =
    rawConfiguredHost === "0.0.0.0" ||
    rawConfiguredHost === "::" ||
    rawConfiguredHost === "[::]";
  const configured = normalizeConfiguredHost(configuredHost);
  if (configured) hosts.add(configured);
  if (wildcardHost) {
    for (const localHost of localInterfaceHosts()) hosts.add(localHost);
  }
  for (const entry of allowedHosts || []) {
    const normalized = normalizeHostEntry(entry);
    if (normalized) hosts.add(normalized);
  }
  for (const host of hosts) {
    if (port && header === `${host}:${port}`) return true;
    if (port === 80 && header === host) return true;
  }
  return false;
}

function isAllowedRefreshOrigin(req, localPort, configuredHost, allowedHosts) {
  const fetchSite = req.headers["sec-fetch-site"];
  if (fetchSite && fetchSite !== "same-origin" && fetchSite !== "none") return false;
  const origin = req.headers.origin;
  if (!origin) return true;
  try {
    const parsed = new URL(origin);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return false;
    return isAllowedHost(parsed.host, localPort, configuredHost, allowedHosts);
  } catch {
    return false;
  }
}

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    ...SECURITY_HEADERS,
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(body),
  });
  res.end(body);
}

function sendText(res, status, text) {
  res.writeHead(status, {
    ...SECURITY_HEADERS,
    "Content-Type": "text/plain; charset=utf-8",
    "Content-Length": Buffer.byteLength(text),
  });
  res.end(text);
}

function parsePositiveInt(raw, fallback, { min = 1, max = Number.MAX_SAFE_INTEGER } = {}) {
  if (raw === null || raw === undefined || raw === "") return fallback;
  if (!/^\d+$/.test(String(raw))) return null;
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < min || value > max) return null;
  return value;
}

function serveStatic(req, res, pathname, publicDir) {
  if (req.method !== "GET" && req.method !== "HEAD") {
    res.setHeader("Allow", "GET, HEAD");
    return sendText(res, 405, "method not allowed");
  }

  let decoded;
  try {
    decoded = decodeURIComponent(pathname);
  } catch {
    return sendText(res, 400, "bad request");
  }
  if (decoded.includes("\0")) return sendText(res, 400, "bad request");

  const requested = decoded === "/" ? "/index.html" : decoded;
  const target = path.resolve(publicDir, `.${requested}`);
  const root = path.resolve(publicDir);
  if (target !== root && !target.startsWith(root + path.sep)) {
    return sendText(res, 403, "forbidden");
  }

  let data;
  try {
    data = fs.readFileSync(target);
  } catch {
    return sendText(res, 404, "not found");
  }
  const headers = {
    ...SECURITY_HEADERS,
    "Content-Type": MIME[path.extname(target).toLowerCase()] || "application/octet-stream",
    "Content-Length": data.length,
  };
  res.writeHead(200, headers);
  res.end(req.method === "HEAD" ? undefined : data);
}

export function createRequestHandler({ config, dashboard }) {
  const publicDir = path.resolve(config.publicDir);

  return async function requestHandler(req, res) {
    let url;
    try {
      url = new URL(req.url || "/", "http://127.0.0.1");
    } catch {
      return sendText(res, 400, "bad request");
    }
    const pathname = url.pathname;
    const localPort = req.socket.localPort || config.port;

    if (!isAllowedHost(req.headers.host, localPort, config.host, config.allowedHosts)) {
      if (pathname.startsWith("/api/")) {
        return sendJson(res, 403, {
          error: { code: "forbidden_host", message: "不允许的 Host" },
        });
      }
      return sendText(res, 403, "forbidden");
    }

    try {
      if (pathname === "/api/dashboard") {
        if (req.method !== "GET") {
          res.setHeader("Allow", "GET");
          return sendJson(res, 405, {
            error: { code: "method_not_allowed", message: "只支持 GET" },
          });
        }
        const range = parseRange(url.searchParams.get("range") || "1h");
        if (!range) {
          return sendJson(res, 400, {
            error: { code: "invalid_range", message: "不支持的时间范围" },
          });
        }
        const provider = parseProviderFilter(url.searchParams.get("provider") || "all");
        if (!provider) {
          return sendJson(res, 400, {
            error: { code: "invalid_provider", message: "不支持的供应商筛选" },
          });
        }
        const account = url.searchParams.get("account") || "all";
        const validAccounts = dashboard.getAccountIds ? dashboard.getAccountIds() : [];
        if (account !== "all" && !validAccounts.includes(account)) {
          return sendJson(res, 400, {
            error: { code: "invalid_account", message: "不支持的账号筛选" },
          });
        }
        if (account !== "all" && provider !== "antigravity") {
          return sendJson(res, 400, {
            error: { code: "invalid_account_scope", message: "账号筛选只适用于反重力" },
          });
        }
        const payload = await dashboard.getDashboard({
          range: range.key,
          provider,
          account,
        });
        return sendJson(res, 200, payload);
      }

      if (pathname === "/api/requests") {
        if (req.method !== "GET") {
          res.setHeader("Allow", "GET");
          return sendJson(res, 405, {
            error: { code: "method_not_allowed", message: "只支持 GET" },
          });
        }
        const range = parseRange(url.searchParams.get("range") || "1h");
        if (!range) {
          return sendJson(res, 400, {
            error: { code: "invalid_range", message: "不支持的时间范围" },
          });
        }
        const provider = parseProviderFilter(url.searchParams.get("provider") || "all");
        if (!provider) {
          return sendJson(res, 400, {
            error: { code: "invalid_provider", message: "不支持的供应商筛选" },
          });
        }
        const account = url.searchParams.get("account") || "all";
        const validAccounts = dashboard.getAccountIds ? dashboard.getAccountIds() : [];
        if (account !== "all" && !validAccounts.includes(account)) {
          return sendJson(res, 400, {
            error: { code: "invalid_account", message: "不支持的账号筛选" },
          });
        }
        if (account !== "all" && provider !== "antigravity") {
          return sendJson(res, 400, {
            error: { code: "invalid_account_scope", message: "账号筛选只适用于反重力" },
          });
        }
        const page = parsePositiveInt(url.searchParams.get("page"), 1, { min: 1, max: 100000 });
        const pageSize = parsePositiveInt(url.searchParams.get("pageSize"), 50, {
          min: 1,
          max: 200,
        });
        if (!page || !pageSize) {
          return sendJson(res, 400, {
            error: { code: "invalid_pagination", message: "分页参数无效" },
          });
        }
        const payload = dashboard.getRequests({
          range: range.key,
          provider,
          account,
          page,
          pageSize,
        });
        return sendJson(res, 200, payload);
      }

      if (pathname === "/api/health") {
        if (req.method !== "GET") {
          res.setHeader("Allow", "GET");
          return sendJson(res, 405, {
            error: { code: "method_not_allowed", message: "只支持 GET" },
          });
        }
        return sendJson(res, 200, dashboard.getHealth());
      }

      if (pathname === "/api/refresh") {
        if (req.method !== "POST") {
          res.setHeader("Allow", "POST");
          return sendJson(res, 405, {
            error: { code: "method_not_allowed", message: "只支持 POST" },
          });
        }
        if (!isAllowedRefreshOrigin(req, localPort, config.host, config.allowedHosts)) {
          return sendJson(res, 403, {
            error: { code: "forbidden_origin", message: "不允许的请求来源" },
          });
        }
        const payload = await dashboard.refresh();
        return sendJson(res, 200, payload);
      }

      if (pathname.startsWith("/api/")) {
        return sendJson(res, 404, {
          error: { code: "not_found", message: "未知接口" },
        });
      }

      return serveStatic(req, res, pathname, publicDir);
    } catch (error) {
      console.error("[monitor] request failed", error?.message || "unknown error");
      if (!res.headersSent) {
        return sendJson(res, 500, {
          error: { code: "internal_error", message: "服务内部错误" },
        });
      }
      res.end();
    }
  };
}

export function createHttpServer({ config, dashboard }) {
  return http.createServer(createRequestHandler({ config, dashboard }));
}
