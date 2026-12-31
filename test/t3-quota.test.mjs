import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { resolveConfig } from "../src/config.mjs";
import { AntigravityAccounts } from "../src/sources/antigravity-accounts.mjs";
import { AntigravityQuotaSource } from "../src/sources/antigravity-quota.mjs";

const hash = (s) => createHash("sha256").update(s).digest("hex");

test("T3 is opt-in, matches by verified login, cleans up and never borrows another account's quota", async (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "test-agy-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const agyBin = path.join(home, "agy");
  const accounts = ["one", "two", "three"].map((id) => ({ id, label: id, emailHash: hash(id + "@example.org") }));
  fs.writeFileSync(path.join(home, "monitor.config.json"), JSON.stringify({ agyBin, antigravityAccounts: accounts }));
  fs.writeFileSync(agyBin, `#!/usr/bin/env node
    const fs = require('fs');
    const args = process.argv.slice(2);
    let pct = 0.5;
    if (args[0] === '--log-file') {
      const token = process.env.HOME + '/.gemini/antigravity-cli/antigravity-oauth-token';
      fs.appendFileSync(__filename + '.runs', process.env.HOME + '\\n');
      if ((fs.statSync(token).mode & 0o777) !== 0o600) process.exit(2);
      const email = JSON.parse(fs.readFileSync(token)).id_token_email;
      pct = email.startsWith('one') ? 0.75 : email.startsWith('two') ? 0.25 : 0.4;
      const login = email.startsWith('two') && fs.existsSync(__filename + '.switch') ? 'one@example.org' : email;
      fs.writeFileSync(args[1], 'applyAuthResult: email=' + login + ', authMethod=test');
      fs.writeFileSync(token, 'refreshed');
    }
    console.log(JSON.stringify({command:{data:{groups:[{name:'Gemini', buckets:[{window:'5h',remaining_fraction:pct}]}]}}}));
  `, { mode: 0o700 });
  const config = resolveConfig({ baseDir: home, home, env: {} });
  assert.equal(config.t3AgyLive, false);
  assert.equal(config.antigravityAccounts.length, 3);
  const originals = accounts.map(({ id }) => {
    const dir = path.join(config.t3UserdataDir, "providers", "antigravity", hash(id), "antigravity-acp");
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, "antigravity-oauth-token");
    fs.writeFileSync(file, JSON.stringify({ id_token_email: id + "@example.org" }));
    return file;
  });
  assert.equal(config.agyBin, agyBin);
  assert.ok(config.t3UserdataDir.startsWith(home + path.sep));
  const accountSource = new AntigravityAccounts(config);
  const source = new AntigravityQuotaSource(config, { accounts: accountSource });
  await source.refresh();
  assert.equal(fs.existsSync(agyBin + ".runs"), false);
  config.t3AgyLive = true;
  await Promise.all([source.refresh(), source.refresh()]);
  const view = () => accountSource.buildQuotaView(source.getSnapshot());
  assert.deepEqual(view().accounts.map((a) => a.source), ["t3", "t3", "t3"]);
  assert.deepEqual(view().accounts.map((a) => a.groups[0].buckets[0].remainingPercent), [75, 25, 40]);
  fs.writeFileSync(agyBin + ".switch", "");
  await source.refresh();
  assert.deepEqual(view().accounts.map((a) => a.source), ["t3", "unavailable", "t3"]);
  assert.equal(view().accounts[1].groups.length, 0);
  assert.equal(view().accounts[2].groups[0].buckets[0].remainingPercent, 40);
  assert.ok(!JSON.stringify(view()).includes("@example.org"));
  const runs = fs.readFileSync(agyBin + ".runs", "utf8").trim().split("\n");
  assert.equal(new Set(runs).size, 6);
  for (const dir of runs) assert.ok(!fs.existsSync(dir));
  for (const file of originals) assert.ok(JSON.parse(fs.readFileSync(file)).id_token_email);
});
