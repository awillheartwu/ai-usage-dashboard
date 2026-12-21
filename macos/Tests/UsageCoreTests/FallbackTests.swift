import Foundation
import Testing

@testable import UsageCore

private func fixture() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let dir = root.appendingPathComponent(".opencodex")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  try Data(#"{"port":12345,"host":"example.invalid"}"#.utf8).write(
    to: dir.appendingPathComponent("runtime-port.json"))
  try Data("fixture-secret\n".utf8).write(to: dir.appendingPathComponent("admin-api-token"))
  return root
}

@Test func emailAccountKeysMergeWithoutLeaking() throws {
  let root = try fixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let dir = root.appendingPathComponent(".antigravity_tools/accounts")
  let cc = root.appendingPathComponent(".cc-switch")
  for path in [dir, cc] {
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
  }
  try Data(
    #"{"antigravityAccounts":[{"id":"alt","label":"小号","ccSwitchAccountId":" ALT@example.com ","managerAccountId":" AM@example.com "}]}"#
      .utf8
  )
  .write(to: root.appendingPathComponent("monitor.config.json"))
  try Data(
    #"{"id":"am@example.com","quota":{"last_updated":1000,"quota_groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.8}]}]}}"#
      .utf8
  )
  .write(to: dir.appendingPathComponent("am@example.com.json"))
  try Data(
    #"{"accounts":{"alt@EXAMPLE.com":{"last_quota":{"queriedAt":1100,"tiers":[{"name":"agy_gemini_five_hour","utilization":79}]}}}}"#
      .utf8
  )
  .write(to: cc.appendingPathComponent("agy_accounts.json"))
  let config = LocalConfig.discover(home: root, custom: nil)
  let all = config.snapshots(home: root, managers: [:])
  #expect(all.count == 2)
  #expect(!String(reflecting: config.accounts).contains("@"))
  #expect(!String(reflecting: all).contains("@"))
  let merged = config.merged(all)
  #expect(merged.map(\.id) == ["agy-alt"])
  #expect(merged.first?.accountLabel == "小号")
  #expect(merged.first?.sourceTag == "CC 缓存")
  #expect(LocalConfig.accountHash("a\nb") == nil)
}

@Test func localPoolUsesLoopbackAndSurvivesRefreshTimeout() async throws {
  let root = try fixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let pool = await OpenCodexFallback.fetch(home: root, enabled: true, manual: true) { req in
    #expect(req.httpMethod == "GET")
    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-secret")
    if req.url?.query == "refresh=1" {
      #expect(req.url?.absoluteString == "http://127.0.0.1:12345/api/provider-quotas?refresh=1")
      throw URLError(.timedOut)
    }
    #expect(req.url?.absoluteString == "http://127.0.0.1:12345/api/quota-pool")
    return Data(
      """
      {"generatedAt":1700000000000,"providers":[
        {"provider":"openai","accounts":[{"plan":"plus"}],"pooled":{"windows":[
          {"kind":"weekly","usedPercent":50},{"id":"5h","usedPercent":11,"resetsAt":"2023-11-14T22:13:20Z"}]}},
        {"provider":"deepseek","pooled":{"windows":[{"label":"API balance (¥17.08)"},{"label":"API balance (USD 0.00)"}]}}
      ]}
      """.utf8)
  }
  #expect(pool?.codex?.detail == "Plus")
  #expect(pool?.codex?.buckets.map(\.remaining) == [89, 50])
  #expect(pool?.codex?.buckets.map(\.name) == ["5 小时", "每周"])
  #expect(pool?.codex?.buckets.first?.reset == Date(timeIntervalSince1970: 1_700_000_000))
  #expect(pool?.deepSeek?.detail == "可用 · CNY 17.08 · USD 0.00")
  #expect(pool?.deepSeek?.time == Date(timeIntervalSince1970: 1_700_000_000))
  #expect(pool?.deepSeek?.sourceTag == "OpenCodex 降级")
  #expect(pool?.codex?.sourceTag == "OpenCodex 降级")
}

@Test func poolRejectsReflectedSecretsAndTransportErrors() async throws {
  let root = try fixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let pool = await OpenCodexFallback.fetch(home: root, enabled: true, manual: false) { _ in
    Data(
      #"{"providers":[{"provider":"openai","accounts":[{"plan":"fixture-secret","windows":[{"id":"7d","usedPercent":120}]}]},{"provider":"deepseek","pooled":{"windows":[{"label":"API balance (fixture-secret)"}]}}]}"#
        .utf8)
  }
  #expect(pool?.codex?.buckets.first?.remaining == 0)
  #expect(pool?.codex?.detail == "")
  #expect(pool?.deepSeek == nil)
  let failed = await OpenCodexFallback.fetch(home: root, enabled: true, manual: false) { _ in
    throw NSError(domain: "fixture-secret", code: 500)
  }
  #expect(failed == nil)
}

@Test func disabledOrInvalidPortNeverSendsCredentials() async throws {
  let root = try fixture()
  defer { try? FileManager.default.removeItem(at: root) }
  for port in ["12345", "0", "65536", "true", #""80@example.invalid""#] {
    try Data("{\"port\":\(port)}".utf8).write(
      to: root.appendingPathComponent(".opencodex/runtime-port.json"))
    let pool = await OpenCodexFallback.fetch(home: root, enabled: port != "12345", manual: true) {
      _ in
      Issue.record("Unexpected third-party request")
      return Data()
    }
    #expect(pool == nil)
  }
}

@Test func passiveFallbackReadsOnlyQuotaPoolSnapshot() async throws {
  let root = try fixture()
  defer { try? FileManager.default.removeItem(at: root) }
  actor Recorder {
    var paths: [String] = []
    func add(_ p: String) { paths.append(p) }
    func all() -> [String] { paths }
  }
  let recorder = Recorder()
  let pool = await OpenCodexFallback.fetch(home: root, enabled: true, manual: false) { req in
    await recorder.add(req.url?.path ?? "")
    return Data(
      #"{"providers":[{"provider":"deepseek","pooled":{"windows":[{"label":"API balance (¥12.50)"}]}}]}"#
        .utf8)
  }
  #expect(pool?.deepSeek?.detail == "可用 · CNY 12.50")
  #expect(await recorder.all() == ["/api/quota-pool"])
}
