import Foundation
import Testing

@testable import UsageCore

private func fixtureHome() throws -> URL {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  return home
}

private func line(_ output: Int, model: String = "claude-sonnet-4-6") -> String {
  #"{"timestamp":"2026-02-01T00:00:00.000Z","type":"assistant","sessionId":"sample-session","message":{"id":"\#(model)-sample","model":"\#(model)","usage":{"input_tokens":3,"cache_read_input_tokens":7,"cache_creation_input_tokens":5,"output_tokens":\#(output)}}}"#
    + "\n"
}

@Test func claudeIncrementalStore() async throws {
  let home = try fixtureHome()
  defer { try? FileManager.default.removeItem(at: home) }
  let dir = home.appendingPathComponent(".claude/projects/project/subagents")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let url = dir.appendingPathComponent("sample.jsonl")
  try Data(
    (line(1) + line(3) + line(2) + line(4, model: "<synthetic>") + line(5, model: "deepseek-chat"))
      .utf8
  ).write(to: url)
  var cursor = Cursor()
  let initial = try Claude.read(url, cursor: &cursor)
  #expect(initial.map(\.provider) == ["Claude Code", "DeepSeek"])
  let first = try #require(initial.first)
  #expect(first.output == 3 && first.input == 15 && first.cached == 7 && first.write == 5)
  #expect(!cursor.state.contains("sample"))
  let store = try Store(directory: home.appendingPathComponent("store"))
  let report = try await store.scan(home: home)
  #expect(report.counts["Claude Code"] == 1 && report.errors.isEmpty)
  let handle = try FileHandle(forWritingTo: url)
  defer { try? handle.close() }
  try handle.seekToEnd()
  try handle.write(contentsOf: Data((line(3) + line(8).dropLast()).utf8))
  #expect(try Claude.read(url, cursor: &cursor).isEmpty)
  try handle.write(contentsOf: Data([10]))
  let update = try Claude.read(url, cursor: &cursor)
  #expect(update.map(\.id) == [first.id] && update.first?.output == 8)
  _ = try await store.scan(home: home)
  let events = try await store.events(from: .distantPast, to: .distantFuture)
  #expect(events.count == 2 && events.first { $0.id == first.id }?.output == 8)
  #expect(RemoteSync.countSessionFiles(in: home) == 1)
  #expect(
    RemoteSync.includeArguments.filter { $0.contains(".claude") } == [
      "--include=/.claude/", "--include=/.claude/projects/", "--include=/.claude/projects/*.jsonl",
      "--include=/.claude/projects/**/", "--include=/.claude/projects/**/*.jsonl",
    ])
}

@Test func claudePrivateQuota() throws {
  let home = try fixtureHome()
  defer { try? FileManager.default.removeItem(at: home) }
  let email = "sample" + "@example.invalid"
  let key = UUID().uuidString
  func save(_ relative: String, _ value: [String: Any]) throws {
    let url = home.appendingPathComponent(relative)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: value).write(to: url)
  }
  try save(
    "monitor.config.json",
    [
      "claudeAccounts": [
        ["id": "alt", "ccSwitchLocalId": "other"],
        ["id": "main", "label": "主号", "emailHash": LocalConfig.digest(email)],
      ]
    ])
  let config = LocalConfig.discover(home: home, custom: nil)
  func cache(_ uuid: String, _ time: Int) -> Record {
    [
      "oauthAccount": ["organizationType": "claude_pro", "emailAddress": uuid == key ? email : ""],
      "cachedUsageUtilization": [
        "accountUuid": uuid, "fetchedAtMs": time,
        "utilization": [
          "five_hour": ["utilization": 0],
          "limits": [["kind": "weekly_all", "percent_precise": 20.5]],
        ],
      ],
    ]
  }
  try save(".claude.json", cache(key, 1_700_000_000_000))
  try save(".cc-switch/claude-accounts/alias/config/.claude.json", cache(key, 1_700_000_000))
  try save(".cc-switch/claude-accounts/other/config/.claude.json", cache("other", 1_699_990_000))
  let quotas = ClaudeQuota.read(
    home: home, config: config, now: Date(timeIntervalSince1970: 1_700_000_001))
  #expect(quotas.map(\.id) == ["claude-alt", "claude-main"])
  let q = try #require(quotas.last)
  #expect(q.detail == "主号 · Pro" && q.sourceTag == ClaudeQuota.cacheTag)
  #expect(q.buckets.map(\.remaining) == [100, 79.5])
  #expect(!q.isStale && quotas.first?.isStale == true)
  #expect(QuotaForecastEngine.canonicalProvider(for: q) == "Claude Code")
  let encoded = String(decoding: try JSONEncoder().encode(quotas), as: UTF8.self)
  #expect(!encoded.contains(email) && !encoded.contains(key))
}

@Test func claudeCustomDirectoryAndRotation() async throws {
  let home = try fixtureHome()
  defer { try? FileManager.default.removeItem(at: home) }
  let dir = home.appendingPathComponent("custom")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let url = dir.appendingPathComponent("custom.jsonl")
  try Data(line(1, model: "o3").utf8).write(to: url)
  #expect(Claude.isClaudeJSONL(url))
  let store = try Store(directory: home.appendingPathComponent("store"))
  let scan = try await store.scan(home: home, extra: [dir])
  #expect(scan.counts["Claude Code"] == 1)
  var cursor = Cursor()
  let initial = try Claude.read(url, cursor: &cursor)
  #expect(initial.first?.provider == "Codex")
  var data = Data(repeating: 32, count: 8 * 1024 * 1024 + 1)
  data.append(Data((line(9) + line(3, model: "ds4")).utf8))
  try data.write(to: url, options: .atomic)
  let rotated = try Claude.read(url, cursor: &cursor)
  #expect(rotated.map(\.provider) == ["DeepSeek"])
  try Data(line(7).utf8).write(to: url)
  #expect(try Claude.read(url, cursor: &cursor).first?.output == 7)
}

@Test func claudeReviewRegressionsSymlinkPrefixAndHistoryDedup() async throws {
  let home = try fixtureHome()
  defer { try? FileManager.default.removeItem(at: home) }

  // 1. Intermediate symlinked `config` dir under CCS must be ignored.
  let outside = home.appendingPathComponent("outside-target")
  try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
  let payload: [String: Any] = [
    "oauthAccount": ["organizationType": "claude_pro"],
    "cachedUsageUtilization": [
      "accountUuid": "escaped-uuid",
      "fetchedAtMs": 1_700_000_000_000,
      "utilization": ["five_hour": ["utilization": 10]],
    ],
  ]
  try JSONSerialization.data(withJSONObject: payload)
    .write(to: outside.appendingPathComponent(".claude.json"))
  let ccsAcct = home.appendingPathComponent(".cc-switch/claude-accounts/symacct")
  try FileManager.default.createDirectory(at: ccsAcct, withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(
    at: ccsAcct.appendingPathComponent("config"), withDestinationURL: outside)
  #expect(ClaudeQuota.read(home: home, config: nil, now: Date(timeIntervalSince1970: 1_700_000_001)).isEmpty)

  // 2. Provider-prefixed `openai/gpt-5` routes to Codex; `anthropic` in OpenCodex imports links cleanly with native Claude.
  let proj = home.appendingPathComponent(".claude/projects/demo")
  try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
  let sessionUrl = proj.appendingPathComponent("s.jsonl")
  try Data((line(4, model: "openai/gpt-5") + line(6, model: "claude-sonnet-4-6")).utf8).write(to: sessionUrl)
  var cursor = Cursor()
  let parsed = try Claude.read(sessionUrl, cursor: &cursor)
  #expect(parsed.map(\.provider) == ["Codex", "Claude Code"])

  let ocFile = home.appendingPathComponent("oc.jsonl")
  let ocLine =
    #"{"timestamp":"2026-02-01T00:00:02.000Z","provider":"anthropic","model":"claude-sonnet-4-6","status":200,"durationMs":1200,"usage":{"inputTokens":15,"cachedInputTokens":7,"cacheCreationInputTokens":5,"outputTokens":6}}"#
    + "\n"
  try Data(ocLine.utf8).write(to: ocFile)
  let imported = try History.read(oc: ocFile, cc: nil)
  #expect(imported.count == 1 && imported[0].provider == "Claude Code")
  let store = try Store(directory: home.appendingPathComponent("store"))
  _ = try await store.scan(home: home)
  let report = try await store.history(imported, commit: true)
  #expect(report.linked == 1 && report.inserted == 0)

  // 3. Full-chain provider exclusion hides Claude from analytics, paging, and filter options without deleting rows.
  let allSnap = try await store.analytics(from: .distantPast, to: .distantFuture, range: .all)
  #expect(allSnap.summary.count == 2)
  let hiddenSnap = try await store.analytics(
    from: .distantPast, to: .distantFuture, range: .all, excludedProviders: ["Claude Code"])
  #expect(hiddenSnap.summary.count == 1 && hiddenSnap.models.map(\.provider) == ["Codex"])
  let hiddenPage = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, excludedProviders: ["Claude Code"])
  #expect(hiddenPage.totalCount == 1 && hiddenPage.items.map(\.provider) == ["Codex"])
  let hiddenOpts = try await store.filterOptions(
    from: .distantPast, to: .distantFuture, excludedProviders: ["Claude Code"])
  #expect(!hiddenOpts.models.contains("claude-sonnet-4-6"))
}
