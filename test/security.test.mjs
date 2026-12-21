import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { createHttpServer, isAllowedHost } from "../src/http.mjs";

function request(port, { method = "GET", pathName = "/", headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host: "127.0.0.1",
        port,
        method,
        path: pathName,
        headers: { Host: `127.0.0.1:${port}`, ...headers },
      },
      (res) => {
        const chunks = [];
        res.on("data", (chunk) => chunks.push(chunk));
        res.on("end", () =>
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks).toString("utf8"),
          }),
        );
      },
    );
    req.on("error", reject);
    req.end();
  });
}

test("isAllowedHost only accepts loopback or configured host with matching port", () => {
  assert.equal(isAllowedHost("127.0.0.1:8610", 8610, "127.0.0.1"), true);
  assert.equal(isAllowedHost("localhost:8610", 8610, "127.0.0.1"), true);
  assert.equal(isAllowedHost("[::1]:8610", 8610, "127.0.0.1"), true);
  assert.equal(isAllowedHost("evil.example:8610", 8610, "127.0.0.1"), false);
  assert.equal(isAllowedHost("127.0.0.1:9999", 8610, "127.0.0.1"), false);
  assert.equal(isAllowedHost("127.0.0.1.evil.example:8610", 8610, "127.0.0.1"), false);
  assert.equal(isAllowedHost("", 8610, "127.0.0.1"), false);
});

test("isAllowedHost supports wildcard LAN mode with local interfaces and allowlist", () => {
  assert.equal(
    isAllowedHost("192.0.2.10:8610", 8610, "0.0.0.0", ["192.0.2.10"]),
    true,
  );
  assert.equal(
    isAllowedHost("evil.example:8610", 8610, "0.0.0.0", ["192.0.2.10"]),
    false,
  );
  const localIPv4 = Object.values(os.networkInterfaces())
    .flat()
    .find((address) => address && !address.internal && address.family === "IPv4");
  if (localIPv4) {
    assert.equal(isAllowedHost(`${localIPv4.address}:8610`, 8610, "0.0.0.0"), true);
  }
});

test("HTTP server enforces host, CSP, validation and static path boundaries", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-http-"));
  const publicDir = path.join(root, "public");
  fs.mkdirSync(publicDir);
  fs.writeFileSync(path.join(publicDir, "index.html"), "<!doctype html><title>ok</title><p>home</p>");
  fs.writeFileSync(path.join(root, "secret.txt"), "TOP-SECRET");

  const dashboard = {
    async getDashboard() {
      return {
        serverTime: Date.now(),
        range: "1h",
        provider: "all",
        summary: {},
        models: [],
        quotas: {},
        sources: [],
      };
    },
    getRequests() {
      return { total: 0, totalPages: 1, page: 1, pageSize: 50, entries: [] };
    },
    getHealth() {
      return { status: "ok", sources: [] };
    },
    async refresh() {
      return { ok: true, refreshedAt: new Date().toISOString(), message: "已刷新" };
    },
    getAccountIds() {
      return ["main", "alt"];
    },
  };

  const server = createHttpServer({
    config: { publicDir, host: "127.0.0.1", port: 0 },
    dashboard,
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const port = server.address().port;

  try {
    const home = await request(port);
    assert.equal(home.status, 200);
    assert.match(home.body, /<title>ok<\/title>/);
    assert.equal(home.headers["x-content-type-options"], "nosniff");
    assert.match(home.headers["content-security-policy"], /script-src 'self'/);
    assert.equal(home.headers["access-control-allow-origin"], undefined);

    const dashboardResponse = await request(port, { pathName: "/api/dashboard" });
    assert.equal(dashboardResponse.status, 200);
    const dashboardBody = JSON.stringify(JSON.parse(dashboardResponse.body));
    assert.equal(dashboardBody.includes("attestationSecret"), false);
    assert.equal(dashboardResponse.headers["access-control-allow-origin"], undefined);

    const invalidRange = await request(port, { pathName: "/api/dashboard?range=bad" });
    assert.equal(invalidRange.status, 400);
    assert.equal(JSON.parse(invalidRange.body).error.code, "invalid_range");

    const invalidAccount = await request(port, {
      pathName: "/api/dashboard?provider=antigravity&account=unknown",
    });
    assert.equal(invalidAccount.status, 400);
    assert.equal(JSON.parse(invalidAccount.body).error.code, "invalid_account");

    const scopedAccount = await request(port, {
      pathName: "/api/dashboard?provider=codex&account=main",
    });
    assert.equal(scopedAccount.status, 400);
    assert.equal(JSON.parse(scopedAccount.body).error.code, "invalid_account_scope");

    const validAccount = await request(port, {
      pathName: "/api/dashboard?provider=antigravity&account=main",
    });
    assert.equal(validAccount.status, 200);

    const invalidPage = await request(port, { pathName: "/api/requests?page=0" });
    assert.equal(invalidPage.status, 400);
    assert.equal(JSON.parse(invalidPage.body).error.code, "invalid_pagination");

    const invalidPageSize = await request(port, { pathName: "/api/requests?pageSize=500" });
    assert.equal(invalidPageSize.status, 400);

    const oldState = await request(port, { pathName: "/api/state" });
    assert.equal(oldState.status, 404);

    const postDashboard = await request(port, { method: "POST", pathName: "/api/dashboard" });
    assert.equal(postDashboard.status, 405);

    const getRefresh = await request(port, { pathName: "/api/refresh" });
    assert.equal(getRefresh.status, 405);

    const sameOriginRefresh = await request(port, {
      method: "POST",
      pathName: "/api/refresh",
      headers: {
        Origin: `http://127.0.0.1:${port}`,
        "Sec-Fetch-Site": "same-origin",
      },
    });
    assert.equal(sameOriginRefresh.status, 200);
    assert.equal(JSON.parse(sameOriginRefresh.body).ok, true);

    const crossOriginRefresh = await request(port, {
      method: "POST",
      pathName: "/api/refresh",
      headers: {
        Origin: "https://evil.example",
        "Sec-Fetch-Site": "cross-site",
      },
    });
    assert.equal(crossOriginRefresh.status, 403);
    assert.equal(JSON.parse(crossOriginRefresh.body).error.code, "forbidden_origin");

    const crossSiteFetch = await request(port, {
      method: "POST",
      pathName: "/api/refresh",
      headers: { "Sec-Fetch-Site": "cross-site" },
    });
    assert.equal(crossSiteFetch.status, 403);

    const crossHost = await request(port, {
      pathName: "/api/dashboard",
      headers: { Host: `evil.example:${port}` },
    });
    assert.equal(crossHost.status, 403);
    assert.match(crossHost.body, /forbidden_host/);
    assert.equal(crossHost.headers["access-control-allow-origin"], undefined);

    const traversal = await request(port, { pathName: "/%2e%2e%2fsecret.txt" });
    assert.equal(traversal.status, 403);
    assert.equal(traversal.body.includes("TOP-SECRET"), false);

    const headHome = await request(port, { method: "HEAD", pathName: "/" });
    assert.equal(headHome.status, 200);
    assert.equal(headHome.body, "");
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("HTTP server accepts configured LAN hostname while rejecting unknown hosts", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "ai-usage-lan-"));
  const publicDir = path.join(root, "public");
  fs.mkdirSync(publicDir);
  fs.writeFileSync(path.join(publicDir, "index.html"), "<!doctype html><title>lan</title>");
  const dashboard = {
    async getDashboard() {
      return { serverTime: Date.now(), summary: {}, models: [], quotas: {}, sources: [] };
    },
    getRequests() {
      return { total: 0, totalPages: 1, page: 1, pageSize: 50, entries: [] };
    },
    getHealth() {
      return { status: "ok", sources: [] };
    },
    async refresh() {
      return { ok: true, message: "额度与数据已刷新" };
    },
  };
  const server = createHttpServer({
    config: { publicDir, host: "0.0.0.0", port: 0, allowedHosts: ["lan.test"] },
    dashboard,
  });
  await new Promise((resolve) => server.listen(0, "0.0.0.0", resolve));
  const port = server.address().port;
  try {
    const lan = await request(port, {
      pathName: "/api/dashboard",
      headers: { Host: `lan.test:${port}` },
    });
    assert.equal(lan.status, 200);

    const unknown = await request(port, {
      pathName: "/api/dashboard",
      headers: { Host: `attacker.test:${port}` },
    });
    assert.equal(unknown.status, 403);

    const lanRefresh = await request(port, {
      method: "POST",
      pathName: "/api/refresh",
      headers: {
        Host: `lan.test:${port}`,
        Origin: `http://lan.test:${port}`,
        "Sec-Fetch-Site": "same-origin",
      },
    });
    assert.equal(lanRefresh.status, 200);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(root, { recursive: true, force: true });
  }
});
