import CryptoKit
import Foundation
import Testing

@testable import UsageCore

private func event(_ id: String = "test") -> Event {
  Event(
    id: id, time: Date(timeIntervalSince1970: 10), provider: "Codex", model: "a", session: "s",
    input: 1000, cached: 700, output: 100, write: 100, source: "oc")
}
@Test func pricingAndUnavailableCache() {
  var p = Price()
  p.model = "a"
  p.input = 10
  p.read = 1
  p.write = 5
  p.output = 20
  var missing = event("unknown")
  missing.cached = nil
  let s = Summary([event(), missing], prices: [p])
  #expect(s.input == 2000)
  #expect(s.ratio == 0.7)
  #expect(s.unpriced == 1)
  #expect(abs((s.costs["USD"] ?? 0) - 0.0052) < 0.000001)
  p.date = Date(timeIntervalSince1970: 11)
  #expect(Summary([event()], prices: [p]).unpriced == 1)
}
@Test func previewCommitAndReopen() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let db = try Store(directory: dir)
  let data = [event(), event("separate")]
  let preview = try await db.history(data, commit: false)
  #expect(preview.inserted == 2)
  #expect(try await db.events(from: .distantPast, to: .distantFuture).isEmpty)
  #expect(try await db.history(data, commit: true).inserted == 2)
  let reopened = try Store(directory: dir)
  #expect(try await reopened.history(data, commit: true).duplicates == 2)
  #expect(try await reopened.events(from: .distantPast, to: event().time).isEmpty)
  #expect(try await reopened.events(from: event().time, to: .distantFuture).count == 2)
}
@Test func webpageQueryAndStorage() throws {
  let fixture =
    #"[{"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"GXU_WEEKLY","percentageUsed":0.26}]}}}}}}]"#
  let q = try AdditionalQuota.gemini(")]}'\n" + fixture, slot: 1)
  #expect(q.buckets.first?.remaining == 74)
  #expect(try AdditionalQuota.geminiURL(slot: 1).path.hasPrefix("/u/1/"))
  #expect(throws: DataIssue.self) { try AdditionalQuota.geminiURL(slot: 10) }
  #expect(throws: DataIssue.self) { try AdditionalQuota.gemini("<html>", slot: 0) }
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("sample.json")
  try Data(
    #"{"id":"sample","token":"private-test","quota":{"last_updated":1797436800,"quota_groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0.25}]}]}}"#
      .utf8
  ).write(to: file)
  let snapshot = try AdditionalQuota.manager(file, alias: "B")
  #expect(snapshot.buckets.first?.remaining == 25)
  #expect(
    !String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("private-test"))
}

@Test func historicalOverlapAndColdReplay() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appendingPathComponent(".codex/sessions")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let json = """
    {"type":"session_meta","payload":{"id":"fixture"}}
    {"type":"turn_context","payload":{"model":"test"}}
    {"timestamp":"2026-12-18T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":300,"output_tokens":30},"last_token_usage":{"input_tokens":300,"cached_input_tokens":20,"output_tokens":30}}}}

    """
  let file = folder.appendingPathComponent("native.jsonl")
  try Data(json.utf8).write(to: file)
  let store = try Store(directory: root)
  #expect(try await store.scan(home: root).changes == 1)
  #expect(try await store.scan(home: root).changes == 0)
  _ = try await store.scan(home: root, force: true)
  let rows = try await store.events(from: .distantPast, to: .distantFuture)
  #expect(rows.count == 1)
  var copy = try #require(rows.first)
  copy.id = "imported"
  copy.source = "oc"
  copy.duration = 180000
  copy.time.addTimeInterval(-181)
  #expect(try await store.history([copy], commit: true).duplicates == 1)
  let joined = try await store.events(from: .distantPast, to: .distantFuture)
  #expect(joined.count == 1)
  #expect(joined.first?.duration == 180000)
  #expect(
    try await store.summary(from: .distantPast, to: .distantFuture, prices: []) == Summary(joined))
  #expect(try await store.cursorKeys().count == 1)
  try FileManager.default.removeItem(at: file)
  _ = try await store.scan(home: root)
  try await store.checkpointAndShrink()
  #expect(try await store.cursorKeys().isEmpty)
  #expect(try await store.events(from: .distantPast, to: .distantFuture, limit: 1).count == 1)
  #expect(
    try await store.events(from: .distantPast, to: .distantFuture, limit: 1, offset: 1).isEmpty)
  copy.id = "new-import"
  copy.time.addTimeInterval(-9999)
  #expect(try await store.history([copy], commit: false).inserted == 1)
}

@Test func conflictStaysUnknown() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let profile = root.appendingPathComponent(
    ".t3/userdata/providers/antigravity/profile/antigravity-acp")
  let logs = profile.appendingPathComponent("log")
  let dbs = profile.appendingPathComponent("conversations")
  for url in [logs, dbs] {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  let id = UUID().uuidString.lowercased()
  try Data().write(to: dbs.appendingPathComponent(id + ".db"))
  let config = root.appendingPathComponent("settings.json")
  let hash = "dev@example.org".utf8
  let digest = SHA256.hash(data: Data(hash)).map { String(format: "%02x", $0) }.joined()
  try Data("{\"antigravityAccounts\":[{\"label\":\"A\",\"emailHash\":\"\(digest)\"}]}".utf8).write(
    to: config)
  try Data("applyAuthResult: email=dev@example.org\n\(id)".utf8).write(
    to: logs.appendingPathComponent("first.log"))
  let index = Attribution.Index()
  #expect(try await index.hints(home: root, config: config)[id] == "A")
  #expect(try await index.hints(home: root, config: config)[id] == "A")
  try Data("applyAuthResult: email=other@example.org\n\(id)".utf8).write(
    to: logs.appendingPathComponent("other.log"))
  #expect(try await index.hints(home: root, config: config).isEmpty)
  // Same-size in-place log changes must not reuse old attribution.
  let log = logs.appendingPathComponent("other.log")
  try Data("applyAuthResult: email=other@example.org\n\(UUID().uuidString)".utf8).write(to: log)
  #expect(try await index.hints(home: root, config: config)[id] == "A")
  try Data("{\"antigravityAccounts\":[{\"label\":\"B\",\"emailHash\":\"\(digest)\"}]}".utf8)
    .write(to: config)
  #expect(try await index.hints(home: root, config: config)[id] == "B")
}

@Test func quotaHistoryIsBoundedAndPersistent() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  let start = Date()
  for i in 0...25 {
    let t = start.addingTimeInterval(Double(i) * 60)
    let q = Quota("web-1", "test", "", [Bucket("5h", 100 - Double(i), nil)], time: t)
    _ = try await store.observe(q, now: t)
  }
  let reopened = try Store(directory: root)
  #expect(try await reopened.samples()["web-1|||5h"]?.count == 24)
  let t = start.addingTimeInterval(1560)
  let q = Quota("web-1", "test", "", [Bucket("5h", 74, nil)], time: t)
  let observed = try await reopened.observe(q, now: t)
  #expect(abs((observed.buckets.first?.burnRatePerHour ?? 0) - 60) < 1e-8)
  #expect(observed.buckets.first?.estimatedDepletion == t.addingTimeInterval(4440))
  _ = try await reopened.observe(q, now: t.addingTimeInterval(21601))
  #expect(try await reopened.samples().isEmpty)
}

@Test func discoveredAccountsAndQuotaPrecedence() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let dir = root.appendingPathComponent(".antigravity_tools/accounts")
  let cc = root.appendingPathComponent(".cc-switch")
  for url in [dir, cc] {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  let file = root.appendingPathComponent("monitor.config.json")
  try Data(
    #"{"antigravityAccounts":[{"id":"main","label":"主号","managerAccountId":"a","ccSwitchAccountId":"x"},{"id":"alt","label":"小号","managerAccountId":"b"}],"geminiWebAccounts":[{"id":"main","label":"主号","accountIndex":"1"}],"geminiWebCookie":"secret"}"#
      .utf8
  ).write(to: file)
  for (id, percent) in [("a", 0.2), ("b", 0.8)] {
    try Data(
      """
      {"id":"\(id)","quota":{"last_updated":1000,"quota_groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":\(percent)}]}]}}
      """.utf8
    ).write(to: dir.appendingPathComponent(id + ".json"))
  }
  try Data(
    #"{"accounts":{"x":{"last_quota":{"queriedAt":1100,"tiers":[{"name":"agy_gemini_five_hour","utilization":79}]}}}}"#
      .utf8
  ).write(to: cc.appendingPathComponent("agy_accounts.json"))
  let config = LocalConfig.discover(home: root, custom: nil)
  #expect(config.slots[1]?.label == "主号")
  let snapshots = config.snapshots(home: root, managers: [:])
  let now = Date(timeIntervalSince1970: 5000)
  let merged = config.merged(snapshots, now: now)
  #expect(merged.map(\.id) == ["agy-main", "agy-alt"])
  #expect(merged.first?.sourceTag == "CC 缓存")
  #expect(merged.first?.isStale == true)
  let live = Quota("agy", "test", "", [Bucket("Gemini · 5 小时", 22, nil)], time: now)
  let q = config.identify(live, snapshots: snapshots, home: root)
  #expect(q.accountLabel == "主号")
  #expect(config.merged(snapshots + [q], now: now).first?.sourceTag == "实时 CLI")
}

@Test func manualGeminiValidation() throws {
  #expect(try AdditionalQuota.manualHeader("a=1;b=2") == "a=1; b=2")
  #expect(throws: DataIssue.format) { try AdditionalQuota.manualHeader("a=1\r\nx=2") }
  #expect(throws: DataIssue.login) { try AdditionalQuota.checkStatus(302) }
  #expect(throws: DataIssue.denied) { try AdditionalQuota.checkStatus(403) }
  #expect(throws: LiveQuotaError.rateLimited("Gemini Web")) { try AdditionalQuota.checkStatus(429) }
  #expect(throws: DataIssue.offline) { try AdditionalQuota.checkStatus(503) }
}

@Test func importedCostKeepsLegacyIdentity() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  func read(_ cost: String) throws -> Event {
    let line = """
      {"timestamp":1700000000000,"model":"custom","usage":{"inputTokens":50},"costUsd":false,"estimatedCostUsd":-1,"cost":\(cost)}
      """
    try Data(line.utf8).write(to: file)
    return try #require(History.read(oc: file, cc: nil).first)
  }
  let before = try read("0")
  let after = try read("1.25")
  #expect(before.cost == nil)
  #expect(before.id == after.id)
  #expect(Summary([after]).costs["USD"] == 1.25)
}

@Test func profileAndSystemAttributionFallbacks() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let profile = root.appendingPathComponent(
    ".t3/userdata/providers/antigravity/" + LocalConfig.digest("provider") + "/antigravity-acp")
  let conversations = profile.appendingPathComponent("conversations")
  let system = root.appendingPathComponent(".gemini")
  for dir in [conversations, system] {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  try Data().write(to: conversations.appendingPathComponent("session.db"))
  let file = root.appendingPathComponent("monitor.config.json")
  try Data(
    """
    {"antigravityAccounts":[{"id":"main","label":"A","t3ProviderId":"provider","emailHash":"\(LocalConfig.digest("a@example.org"))"},{"id":"alt","label":"B","emailHash":"\(LocalConfig.digest("b@example.org"))"}]}
    """.utf8
  ).write(to: file)
  #expect(try Attribution.hints(home: root, config: file)["session"] == "A")
  try Data(#"{"id_token_email":"B@example.org"}"#.utf8).write(
    to: system.appendingPathComponent("jetski-standalone-oauth-token"))
  #expect(try Attribution.hints(home: root, config: file)["session"] == "B")
  try Data(#"{"id_token_email":"a@example.org"}"#.utf8).write(
    to: profile.appendingPathComponent("antigravity-oauth-token"))
  #expect(try Attribution.hints(home: root, config: file)["session"] == "A")
}
