import CryptoKit
import Foundation
import Testing
@testable import UsageCore

@Test func onlineBackupProducesConsistentSQLiteAndRejectsSourceOverwrite() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let store = try Store(directory: dir)
  let quota = Quota("codex", "Codex", "Plus", [Bucket("5h", 80)])
  try await store.persist([quota])

  // Must refuse overwriting active database or WAL/SHM sidecars.
  let liveDB = dir.appendingPathComponent("usage.sqlite")
  await #expect(throws: StoreError.invalidBackupDestination) {
    try await store.backup(to: liveDB)
  }
  await #expect(throws: StoreError.invalidBackupDestination) {
    try await store.backup(to: URL(fileURLWithPath: liveDB.path + "-wal"))
  }

  // Must create an integrity-checked standalone snapshot with strict 0600 permissions.
  let backupDir = dir.appendingPathComponent("backups")
  let backupFile = backupDir.appendingPathComponent("usage.sqlite")
  try await store.backup(to: backupFile)
  let attrs = try FileManager.default.attributesOfItem(atPath: backupFile.path)
  let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
  #expect((perms & 0o777) == 0o600)

  // Must refuse overwriting a destination that has an existing sibling -wal file.
  let walTarget = backupDir.appendingPathComponent("with-wal.sqlite")
  try Data("wal".utf8).write(to: URL(fileURLWithPath: walTarget.path + "-wal"))
  await #expect(throws: StoreError.invalidBackupDestination) {
    try await store.backup(to: walTarget)
  }

  let restored = try Store(directory: backupDir)
  let restoredQuotas = try await restored.quotas()
  #expect(restoredQuotas.count == 1)
  #expect(restoredQuotas.first?.id == "codex")
}

@Test func clearQuotaCacheClearsSnapshotsAndBurnRateHistory() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let store = try Store(directory: dir)
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  let q1 = Quota("codex", "Codex", "Plus", [Bucket("5h", 90)], time: t0, sourceTag: "CLI", accountId: "a")
  let q2 = Quota("codex", "Codex", "Plus", [Bucket("5h", 70)], time: t0.addingTimeInterval(3600), sourceTag: "CLI", accountId: "a")
  _ = try await store.observe(q1, now: t0)
  let observed = try await store.observe(q2, now: t0.addingTimeInterval(3600))
  #expect(observed.buckets.first?.burnRatePerHour != nil)
  try await store.persist([observed])

  try await store.clearQuotaCache()
  #expect(try await store.quotas().isEmpty)

  // After clearing, a single new observation must not compute burn rate from erased history.
  let q3 = Quota("codex", "Codex", "Plus", [Bucket("5h", 60)], time: t0.addingTimeInterval(4200), sourceTag: "CLI", accountId: "a")
  let fresh = try await store.observe(q3, now: t0.addingTimeInterval(4200))
  #expect(fresh.buckets.first?.burnRatePerHour == nil)
}

@Test func observeIsolatesBurnRateAcrossSourceAndAccountScopes() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let store = try Store(directory: dir)
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  let chromeQ = Quota("web-0", "Gemini Web", "", [Bucket("5h", 90)], time: t0, sourceTag: "Chrome Cookie", accountId: "main")
  let manualQ = Quota("web-0", "Gemini Web", "", [Bucket("5h", 50)], time: t0.addingTimeInterval(3600), sourceTag: "手动 Cookie", accountId: "main")
  _ = try await store.observe(chromeQ, now: t0)
  let afterSwitch = try await store.observe(manualQ, now: t0.addingTimeInterval(3600))
  #expect(afterSwitch.buckets.first?.burnRatePerHour == nil)
}

@Test func chromeKeyCacheCoalescesConcurrentLoadsExpiresActivelyAndCancelsInFlightOnClear() async throws {
  let cache = ChromeKeyCache(ttlSeconds: 0.12)
  actor Counter {
    var count = 0
    func inc() -> Int { count += 1; return count }
  }
  let counter = Counter()

  // 1. Coalesce concurrent callers into a single loader invocation.
  async let k1 = cache.key {
    let n = await counter.inc()
    try await Task.sleep(for: .milliseconds(30))
    return Data(repeating: UInt8(n), count: 16)
  }
  async let k2 = cache.key {
    let n = await counter.inc()
    try await Task.sleep(for: .milliseconds(30))
    return Data(repeating: UInt8(n), count: 16)
  }
  let (r1, r2) = try await (k1, k2)
  #expect(r1 == r2)
  #expect(await counter.count == 1)
  #expect(await cache.hasCachedKey() == true)

  // 2. Active TTL timer clears key from memory without any subsequent key() call.
  try await Task.sleep(for: .milliseconds(220))
  #expect(await cache.hasCachedKey() == false)

  // 3. Calling clear() while a load is genuinely in-flight prevents returning or caching stale key.
  let inFlightTask = Task<Data, Error> {
    try await cache.key {
      let n = await counter.inc()
      try? await Task.sleep(for: .milliseconds(100))
      return Data(repeating: UInt8(n), count: 16)
    }
  }
  try await Task.sleep(for: .milliseconds(25))
  await cache.clear()
  do {
    _ = try await inFlightTask.value
    Issue.record("Expected CancellationError when cache is cleared mid-flight")
  } catch is CancellationError {
    // Expected
  }
  #expect(await cache.hasCachedKey() == false)
}

@Test func autoDiscoveryPrefersEmailHashOverQuotaSimilarityAndAvoidsMisattribution() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let mainHash = SHA256.hash(data: Data("main@example.com".utf8)).map { String(format: "%02x", $0) }.joined()
  let altHash = SHA256.hash(data: Data("alt@example.com".utf8)).map { String(format: "%02x", $0) }.joined()
  let configJSON = """
    {
      "antigravityAccounts": [
        { "id": "main", "label": "主号", "emailHash": "\(mainHash)" },
        { "id": "alt", "label": "小号", "emailHash": "\(altHash)" }
      ]
    }
    """
  let configURL = dir.appendingPathComponent("monitor.config.json")
  try Data(configJSON.utf8).write(to: configURL)

  // Token says alt@example.com, even though snapshot for "main" has identical bucket percentages!
  let tokenJSON = #"{"id_token_email":"alt@example.com"}"#
  try Data(tokenJSON.utf8).write(to: dir.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))

  let config = LocalConfig.discover(home: dir, custom: configURL)
  let live = Quota("agy", "Antigravity", "", [Bucket("Gemini · 5 小时", 72)])
  let mainSnapshot = Quota("agy-main", "Antigravity", "", [Bucket("Gemini · 5 小时", 72)], sourceTag: "AM 快照", accountId: "main", accountLabel: "主号")

  let identified = config.identify(live, snapshots: [mainSnapshot], home: dir)
  #expect(identified.accountId == "alt")
  #expect(identified.accountLabel == "小号")

  // Unknown email in token must NOT falsely match mainSnapshot by quota similarity.
  let unknownToken = #"{"id_token_email":"stranger@example.com"}"#
  try Data(unknownToken.utf8).write(to: dir.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))
  let unconfirmed = config.identify(live, snapshots: [mainSnapshot], home: dir)
  #expect(unconfirmed.accountId == nil)
  #expect(unconfirmed.id == "agy")

  // Even when configured accounts have NO emailHash at all, presence of token identity
  // must NOT silently fall back to weak quota-window similarity.
  let noHashConfigJSON = """
    {
      "antigravityAccounts": [
        { "id": "main", "label": "主号" }
      ]
    }
    """
  let noHashURL = dir.appendingPathComponent("no-hash.config.json")
  try Data(noHashConfigJSON.utf8).write(to: noHashURL)
  let noHashConfig = LocalConfig.discover(home: dir, custom: noHashURL)
  let unconfirmedNoHash = noHashConfig.identify(live, snapshots: [mainSnapshot], home: dir)
  #expect(unconfirmedNoHash.accountId == nil)
  #expect(unconfirmedNoHash.id == "agy")
}

@Test func sanitizeAliasRejectsEmailsCredentialsAndControlChars() {
  #expect(LocalConfig.sanitizeAlias("  主号  ") == "主号")
  #expect(LocalConfig.sanitizeAlias("user@example.com") == nil)
  #expect(LocalConfig.sanitizeAlias("Bearer secret") == nil)
  #expect(LocalConfig.sanitizeAlias("sk-123456") == nil)
  #expect(LocalConfig.sanitizeAlias("line1\nline2") == nil)
  #expect(LocalConfig.sanitizeAlias(String(repeating: "a", count: 65)) == nil)
}
