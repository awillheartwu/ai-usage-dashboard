import Foundation
import Testing

@testable import UsageCore

private let priceFixture = Data("""
  {
    "openai/GPT-test":{"input_cost_per_token":0.000002,"output_cost_per_token":0.000008,
      "cache_read_input_token_cost":0.0000005,"cache_creation_input_token_cost":0.000003},
    "anthropic/claude-a":{"input_cost_per_token":1,"output_cost_per_token":2},
    "claude-a":{"input_cost_per_token":0.000001,"output_cost_per_token":0.000002},
    "google/gemini-a":{"input_cost_per_token":0,"output_cost_per_token":0},
    "deepseek/deepseek-chat":{"input_cost_per_token":1,"output_cost_per_token":2},
    "o3-mini":{"input_cost_per_token":1,"output_cost_per_token":2},
    "codex-mini":{"input_cost_per_token":1,"output_cost_per_token":2},
    "other":{"input_cost_per_token":1,"output_cost_per_token":2},
    "gpt-negative":{"input_cost_per_token":-1,"output_cost_per_token":2},
    "gpt-invalid":{"input_cost_per_token":true,"output_cost_per_token":2},
    "gpt-cache":{"input_cost_per_token":1,"output_cost_per_token":2,"cache_read_input_token_cost":-1},
    "gpt-overflow":{"input_cost_per_token":1e307,"output_cost_per_token":2},
    "gpt-missing":{"input_cost_per_token":1}
  }
  """.utf8)

@Test func liteLLMFiltersAndConverts() throws {
  let prices = try RemotePricing.prices(from: priceFixture)
  #expect(prices.map(\.model) == [
    "claude-a", "codex-mini", "deepseek-chat", "gemini-a", "gpt-test", "o3-mini",
  ])
  #expect(prices.first?.input == 1)
  let gpt = try #require(prices.first { $0.model == "gpt-test" })
  #expect(gpt.input == 2 && gpt.output == 8 && gpt.read == 0.5 && gpt.write == 3)
  #expect(!gpt.isBuiltin && gpt.currency == "USD")
  #expect(throws: URLError.self) { try RemotePricing.prices(from: Data("{}".utf8)) }
}

@Test func frankfurterAndSnapshotPersistence() async throws {
  let snapshot = try await RemotePricing.fetch { url, limit in
    #expect(url.scheme == "https")
    if url.host == "raw.githubusercontent.com" {
      #expect(limit == 16 * 1024 * 1024)
      return priceFixture
    }
    #expect(limit == 256 * 1024)
    #expect(url.absoluteString == "https://api.frankfurter.app/latest?from=USD&to=CNY")
    return Data(#"{"rates":{"CNY":7.15}}"#.utf8)
  }
  #expect(snapshot.usdToCnyRate == 7.15 && snapshot.rateSource == "Frankfurter (ECB)")
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = try Store(directory: dir)
  #expect(try await store.remotePricing() == nil)
  try await store.saveRemotePricing(snapshot)
  let reopened = try Store(directory: dir)
  #expect(try await reopened.remotePricing() == snapshot)
}

@Test func invalidPrimaryRateUsesSecondary() async throws {
  let snapshot = try await RemotePricing.fetch { url, _ in
    if url.host == "raw.githubusercontent.com" { return priceFixture }
    if url.host == "api.frankfurter.app" { return Data(#"{"rates":{"CNY":21}}"#.utf8) }
    #expect(url.absoluteString == "https://open.er-api.com/v6/latest/USD")
    return Data(#"{"rates":{"CNY":7.11}}"#.utf8)
  }
  #expect(snapshot.rateSource == "open.er-api.com" && snapshot.usdToCnyRate == 7.11)
  let offline: RemotePricing.Transport = { url, _ in
    if url.host == "raw.githubusercontent.com" { return priceFixture }
    throw URLError(.timedOut)
  }
  let cached = try await RemotePricing.fetch(previous: snapshot, transport: offline)
  #expect(cached.usdToCnyRate == 7.11)
  let manual = try await RemotePricing.fetch(fallbackRate: 6.95, transport: offline)
  #expect(manual.usdToCnyRate == 6.95)
}

@Test func oversizedPriceResponseRejected() async {
  await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
    try await RemotePricing.fetch { _, limit in Data(count: limit + 1) }
  }
}

@Test func retentionKeepsBoundaryAndUnlinksSurvivor() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = try Store(directory: dir)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let cutoff = now.addingTimeInterval(-180 * 86400)
  let native = Event(
    id: "native", time: cutoff.addingTimeInterval(-1), provider: "Codex", model: "gpt-test",
    session: "a", input: 1, cached: nil, output: 2)
  var imported = native
  imported.id = "imported"
  imported.source = "oc"
  imported.time = cutoff
  let report = try await store.history([native, imported], commit: true)
  #expect(report.linked == 1)
  #expect(try await store.pruneEvents(olderThanDays: 0, now: now) == 0)
  #expect(try await store.events(from: .distantPast, to: now).map(\.id) == ["native"])
  #expect(try await store.pruneEvents(olderThanDays: 180, now: now) == 1)
  #expect(try await store.events(from: .distantPast, to: now).map(\.id) == ["imported"])
  #expect(try await store.pruneEvents(olderThanDays: 180, now: now) == 0)
}
