import Foundation
import XCTest

@testable import UsageCore

final class CodexNativeJSONLContractTests: XCTestCase {
  func testNativeDeepSeekIncrementalReadWaitsForCompleteLine() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("rollout.jsonl")

    let t0 = "2026-12-20T00:00:00.000Z"
    let t1 = "2026-12-20T00:00:01.000Z"
    let t2 = "2026-12-20T00:00:02.000Z"
    let firstBatch = try lines([
      sessionMeta(id: "sess-codex-1", timestamp: t0),
      turnContext(model: "deepseek/deepseek-flash", timestamp: t0),
      tokenCount(
        timestamp: t1,
        total: usage(input: 100, cached: 40, output: 20, reasoning: 5),
        last: usage(input: 100, cached: 40, output: 20, reasoning: 5)
      ),
    ])
    let secondLine = try line(
      tokenCount(
        timestamp: t2,
        total: usage(input: 160, cached: 55, output: 25, reasoning: 5),
        last: usage(input: 60, cached: 15, output: 5)
      ))
    let splitIndex = secondLine.index(secondLine.startIndex, offsetBy: secondLine.count / 2)
    let partial = String(secondLine[..<splitIndex])

    try write(firstBatch + partial, to: file)
    var cursor = Cursor()
    let firstRead = try Codex.read(file, cursor: &cursor)

    XCTAssertEqual(firstRead.count, 1)
    XCTAssertEqual(cursor.offset, Int64(firstBatch.utf8.count))
    XCTAssertFalse(cursor.state.isEmpty)
    let first = try XCTUnwrap(firstRead.first)
    XCTAssertTrue(first.id.hasPrefix("codex-"))
    XCTAssertEqual(first.time, isoDate(t1))
    XCTAssertEqual(first.provider, "DeepSeek")
    XCTAssertEqual(first.model, "deepseek/deepseek-flash")
    XCTAssertEqual(first.session, "sess-codex-1")
    XCTAssertEqual(first.input, 100)
    XCTAssertEqual(first.cached, 40)
    XCTAssertEqual(first.output, 20)
    XCTAssertEqual(first.write, 0)
    XCTAssertEqual(first.reasoning, 5)
    XCTAssertNil(first.account)
    XCTAssertEqual(first.source, "native")

    try append(String(secondLine[splitIndex...]), to: file)
    let secondRead = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(secondRead.count, 1)
    XCTAssertEqual(cursor.offset, Int64((firstBatch + secondLine).utf8.count))

    let second = try XCTUnwrap(secondRead.first)
    XCTAssertEqual(second.time, isoDate(t2))
    XCTAssertEqual(second.provider, "DeepSeek")
    XCTAssertEqual(second.model, "deepseek/deepseek-flash")
    XCTAssertEqual(second.session, "sess-codex-1")
    XCTAssertEqual(second.input, 60)
    XCTAssertEqual(second.cached, 15)
    XCTAssertEqual(second.output, 5)
    XCTAssertNotEqual(first.id, second.id)

    XCTAssertTrue(try Codex.read(file, cursor: &cursor).isEmpty)
    XCTAssertEqual(cursor.offset, Int64((firstBatch + secondLine).utf8.count))
  }

  func testProviderDetectionFollowsRawModelAndExplicitProvider() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("models.jsonl")

    let content = try lines([
      sessionMeta(id: "session-models", timestamp: "2026-12-20T01:00:00.000Z"),
      turnContext(model: "gpt-6.3-astra", timestamp: "2026-12-20T01:00:00.000Z"),
      tokenCount(
        timestamp: "2026-12-20T01:00:01.000Z",
        total: usage(input: 100, cached: 50, output: 10),
        last: usage(input: 100, cached: 50, output: 10)
      ),
      turnContext(model: "deepseek/deepseek-reasoner", timestamp: "2026-12-20T01:00:02.000Z"),
      tokenCount(
        timestamp: "2026-12-20T01:00:03.000Z",
        total: usage(input: 140, cached: 65, output: 15),
        last: usage(input: 40, cached: 15, output: 5)
      ),
      turnContext(
        model: "mystery-model",
        modelProvider: "deepseek",
        timestamp: "2026-12-20T01:00:04.000Z"
      ),
      tokenCount(
        timestamp: "2026-12-20T01:00:05.000Z",
        total: usage(input: 170, cached: 75, output: 20),
        last: usage(input: 30, cached: 10, output: 5)
      ),
      turnContext(
        model: "mystery-model",
        modelProvider: "openai",
        timestamp: "2026-12-20T01:00:06.000Z"
      ),
      tokenCount(
        timestamp: "2026-12-20T01:00:07.000Z",
        total: usage(input: 210, cached: 85, output: 25),
        last: usage(input: 40, cached: 10, output: 5)
      ),
    ])
    try write(content, to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 4)
    XCTAssertEqual(events.map(\.provider), ["Codex", "DeepSeek", "DeepSeek", "Codex"])
    XCTAssertEqual(
      events.map(\.model),
      ["gpt-6.3-astra", "deepseek/deepseek-reasoner", "mystery-model", "mystery-model"]
    )
    XCTAssertEqual(events.map(\.input), [100, 40, 30, 40])
    XCTAssertEqual(events.map(\.cached), [50, 15, 10, 10])
    XCTAssertTrue(events.allSatisfy { $0.account == nil })
  }

  func testRepeatedSnapshotsAndCompactionDoNotDuplicateUsage() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("dedup.jsonl")

    let firstTotal = usage(input: 100, cached: 40, output: 20)
    let content = try lines([
      sessionMeta(id: "session-dedup", timestamp: "2026-12-20T02:00:00.000Z"),
      turnContext(model: "gpt-6.2-sol", timestamp: "2026-12-20T02:00:00.000Z"),
      tokenCount(timestamp: "2026-12-20T02:00:01.000Z", total: firstTotal, last: firstTotal),
      tokenCount(timestamp: "2026-12-20T02:00:02.000Z", total: firstTotal, last: firstTotal),
      tokenCount(
        timestamp: "2026-12-20T02:00:03.000Z",
        total: firstTotal,
        last: usage(input: 80, cached: 20, output: 10)
      ),
      [
        "timestamp": "2026-12-20T02:00:04.000Z", "type": "compacted",
        "payload": ["window_number": 1],
      ],
      tokenCount(
        timestamp: "2026-12-20T02:00:05.000Z",
        total: firstTotal,
        last: usage(input: 0, cached: 0, output: 0, total: 37_385)
      ),
      tokenCount(
        timestamp: "2026-12-20T02:00:06.000Z",
        total: usage(input: 150, cached: 50, output: 30),
        last: usage(input: 50, cached: 10, output: 10)
      ),
      tokenCount(
        timestamp: "2026-12-20T02:00:07.000Z",
        total: usage(input: 200, cached: 60, output: 40),
        last: usage(input: 50, cached: 10, output: 10)
      ),
    ])
    try write(content, to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 3)
    XCTAssertEqual(events.map(\.input), [100, 50, 50])
    XCTAssertEqual(Set(events.map(\.id)).count, 3)
    XCTAssertEqual(events.last?.time, isoDate("2026-12-20T02:00:07.000Z"))
  }

  func testCumulativeResetReemitsLastAndSkipsZeroSnapshot() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("reset.jsonl")

    let content = try lines([
      sessionMeta(id: "session-reset", timestamp: "2026-12-20T03:00:00.000Z"),
      turnContext(model: "gpt-6.3-astra", timestamp: "2026-12-20T03:00:00.000Z"),
      tokenCount(
        timestamp: "2026-12-20T03:00:01.000Z",
        total: usage(input: 100, cached: 40, output: 20),
        last: usage(input: 100, cached: 40, output: 20)
      ),
      tokenCount(
        timestamp: "2026-12-20T03:00:02.000Z",
        total: usage(input: 30, cached: 10, output: 5),
        last: usage(input: 30, cached: 10, output: 5)
      ),
      tokenCount(
        timestamp: "2026-12-20T03:00:03.000Z",
        total: usage(input: 30, cached: 10, output: 5),
        last: usage(input: 0, cached: 0, output: 0)
      ),
      tokenCount(
        timestamp: "2026-12-20T03:00:04.000Z",
        total: usage(input: 50, cached: 15, output: 10),
        last: usage(input: 20, cached: 5, output: 5)
      ),
    ])
    try write(content, to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 3)
    XCTAssertEqual(events.map(\.input), [100, 30, 20])
    XCTAssertEqual(events.map(\.output), [20, 5, 5])
    XCTAssertEqual(
      events.map(\.time),
      [
        isoDate("2026-12-20T03:00:01.000Z"),
        isoDate("2026-12-20T03:00:02.000Z"),
        isoDate("2026-12-20T03:00:04.000Z"),
      ])
  }

  func testForkInheritanceUsesLastUsageAndSkipsHistoryCutoff() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("fork.jsonl")

    let content = try lines([
      sessionMeta(
        id: "child-session",
        sessionID: "parent-session",
        parentThread: "parent-session",
        historyEndOrdinal: 10,
        timestamp: "2026-12-20T04:00:00.000Z"
      ),
      turnContext(model: "deepseek/deepseek-flash", timestamp: "2026-12-20T04:00:00.000Z"),
      tokenCount(
        timestamp: "2026-12-20T04:00:00.500Z",
        ordinal: 9,
        total: usage(input: 1_000, cached: 900, output: 100),
        last: usage(input: 1_000, cached: 900, output: 100)
      ),
      tokenCount(
        timestamp: "2026-12-20T04:00:01.000Z",
        ordinal: 10,
        total: usage(input: 1_100, cached: 950, output: 110),
        last: usage(input: 100, cached: 50, output: 10)
      ),
      tokenCount(
        timestamp: "2026-12-20T04:00:02.000Z",
        ordinal: 11,
        total: usage(input: 1_170, cached: 980, output: 118),
        last: usage(input: 70, cached: 30, output: 8)
      ),
    ])
    try write(content, to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events.map(\.input), [100, 70])
    XCTAssertEqual(events.map(\.cached), [50, 30])
    XCTAssertEqual(events.map(\.output), [10, 8])
    XCTAssertTrue(events.allSatisfy { $0.session == "child-session" })
    XCTAssertTrue(events.allSatisfy { $0.provider == "DeepSeek" })
    XCTAssertTrue(events.allSatisfy { $0.account == nil })

    var freshCursor = Cursor()
    let fresh = try Codex.read(file, cursor: &freshCursor)
    XCTAssertEqual(fresh.map(\.id), events.map(\.id))
  }

  func testTruncationRewriteAndReplacementDeduplicateWithStableIDs() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("replace.jsonl")
    let copy = directory.appendingPathComponent("copy.jsonl")

    let header = try lines([
      sessionMeta(id: "session-rescan", timestamp: "2026-12-20T05:00:00.000Z"),
      turnContext(model: "gpt-6.3-astra", timestamp: "2026-12-20T05:00:00.000Z"),
    ])
    let eventA = try line(
      tokenCount(
        timestamp: "2026-12-20T05:00:01.000Z",
        total: usage(input: 100, cached: 40, output: 20),
        last: usage(input: 100, cached: 40, output: 20)
      ))
    let eventB = try line(
      tokenCount(
        timestamp: "2026-12-20T05:00:02.000Z",
        total: usage(input: 150, cached: 55, output: 25),
        last: usage(input: 50, cached: 15, output: 5)
      ))
    let eventC = try line(
      tokenCount(
        timestamp: "2026-12-20T05:00:03.000Z",
        total: usage(input: 180, cached: 65, output: 30),
        last: usage(input: 30, cached: 10, output: 5)
      ))
    let eventD = try line(
      tokenCount(
        timestamp: "2026-12-20T05:00:04.000Z",
        total: usage(input: 210, cached: 75, output: 35),
        last: usage(input: 30, cached: 10, output: 5)
      ))

    try write(header + eventA + eventB, to: file)
    var cursor = Cursor()
    let initial = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(initial.count, 2)
    XCTAssertEqual(Set(initial.map(\.id)).count, 2)

    try FileManager.default.copyItem(at: file, to: copy)
    var copyCursor = Cursor()
    XCTAssertEqual(try Codex.read(copy, cursor: &copyCursor), initial)

    try write(header + eventA + eventB + eventC, to: file)
    let afterRewrite = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(afterRewrite.count, 1)
    XCTAssertEqual(afterRewrite.first?.time, isoDate("2026-12-20T05:00:03.000Z"))
    XCTAssertEqual(afterRewrite.first?.input, 30)
    XCTAssertFalse(initial.map(\.id).contains(try XCTUnwrap(afterRewrite.first?.id)))

    try write(header + eventA, to: file)
    XCTAssertTrue(try Codex.read(file, cursor: &cursor).isEmpty)
    try append(eventB, to: file)
    XCTAssertTrue(try Codex.read(file, cursor: &cursor).isEmpty)
    try append(eventD, to: file)
    let afterTruncatedAppend = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(afterTruncatedAppend.count, 1)
    XCTAssertEqual(afterTruncatedAppend.first?.time, isoDate("2026-12-20T05:00:04.000Z"))
    XCTAssertEqual(afterTruncatedAppend.first?.input, 30)

    let replacement = try lines([
      sessionMeta(id: "session-replacement", timestamp: "2026-12-20T05:10:00.000Z"),
      turnContext(model: "gpt-6.2-sol", timestamp: "2026-12-20T05:10:00.000Z"),
      tokenCount(
        timestamp: "2026-12-20T05:10:01.000Z",
        total: usage(input: 44, cached: 10, output: 6),
        last: usage(input: 44, cached: 10, output: 6)
      ),
    ])
    try write(replacement, to: file)
    let afterReplacement = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(afterReplacement.count, 1)
    XCTAssertEqual(afterReplacement.first?.session, "session-replacement")
    XCTAssertEqual(afterReplacement.first?.input, 44)
  }

  func testMovingFileContinuesWithoutReemitting() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
    let archived = directory.appendingPathComponent("archived_sessions", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
    let original = sessions.appendingPathComponent("rollout.jsonl")
    let moved = archived.appendingPathComponent("rollout.jsonl")

    let header = try lines([
      sessionMeta(id: "session-move", timestamp: "2026-12-20T06:00:00.000Z"),
      turnContext(model: "gpt-6.3-astra", timestamp: "2026-12-20T06:00:00.000Z"),
    ])
    let eventA = try line(
      tokenCount(
        timestamp: "2026-12-20T06:00:01.000Z",
        total: usage(input: 100, cached: 20, output: 10),
        last: usage(input: 100, cached: 20, output: 10)
      ))
    let eventB = try line(
      tokenCount(
        timestamp: "2026-12-20T06:00:02.000Z",
        total: usage(input: 150, cached: 35, output: 15),
        last: usage(input: 50, cached: 15, output: 5)
      ))
    let eventC = try line(
      tokenCount(
        timestamp: "2026-12-20T06:00:03.000Z",
        total: usage(input: 180, cached: 45, output: 20),
        last: usage(input: 30, cached: 10, output: 5)
      ))

    try write(header + eventA, to: original)
    var cursor = Cursor()
    let first = try Codex.read(original, cursor: &cursor)
    XCTAssertEqual(first.count, 1)
    try append(eventB, to: original)
    let second = try Codex.read(original, cursor: &cursor)
    XCTAssertEqual(second.count, 1)

    try FileManager.default.moveItem(at: original, to: moved)
    XCTAssertTrue(try Codex.read(moved, cursor: &cursor).isEmpty)
    try append(eventC, to: moved)
    let third = try Codex.read(moved, cursor: &cursor)
    XCTAssertEqual(third.count, 1)
    XCTAssertEqual(third.first?.time, isoDate("2026-12-20T06:00:03.000Z"))

    var freshCursor = Cursor()
    let fresh = try Codex.read(moved, cursor: &freshCursor)
    XCTAssertEqual(fresh.map(\.id), (first + second + third).map(\.id))
  }

  func testOffsetBootstrapAndMalformedLinesPreserveBoundaries() throws {
    let directory = try makeCodexTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("offset.jsonl")

    let firstLine = try line(
      sessionMeta(id: "session-offset", timestamp: "2026-12-20T07:00:00.000Z"))
    let contextLine = try line(
      turnContext(model: "deepseek/deepseek-chat", timestamp: "2026-12-20T07:00:00.000Z"))
    let eventA = try line(
      tokenCount(
        timestamp: "2026-12-20T07:00:01.000Z",
        total: usage(input: 100, cached: 40, output: 20),
        last: usage(input: 100, cached: 40, output: 20)
      ))
    let eventB = try line(
      tokenCount(
        timestamp: "2026-12-20T07:00:02.000Z",
        total: usage(input: 140, cached: 55, output: 25),
        last: usage(input: 40, cached: 15, output: 5)
      ))
    let malformed = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\"\n"
    let unknown =
      "{\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"text\":\"ignored\"}}\n"
    let prefix = "\u{FEFF}" + firstLine + contextLine + eventA
    let content = prefix + "\n" + malformed + unknown + eventB + "\r\n"
    try write(content, to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events.map(\.input), [100, 40])
    XCTAssertTrue(events.allSatisfy { $0.provider == "DeepSeek" })
    XCTAssertEqual(cursor.offset, Int64(content.utf8.count))

    var explicitOffset = Cursor()
    explicitOffset.offset = Int64(prefix.utf8.count)
    let resumed = try Codex.read(file, cursor: &explicitOffset)
    XCTAssertEqual(resumed.count, 1)
    XCTAssertEqual(resumed.first?.input, 40)
    XCTAssertEqual(resumed.first?.session, "session-offset")
    XCTAssertEqual(resumed.first?.model, "deepseek/deepseek-chat")
    XCTAssertEqual(resumed.first?.provider, "DeepSeek")
  }

  func testMissingFileThrows() throws {
    let missing = FileManager.default.temporaryDirectory
      .appendingPathComponent("codex-missing-\(UUID().uuidString).jsonl")
    var cursor = Cursor()
    XCTAssertThrowsError(try Codex.read(missing, cursor: &cursor))
  }

  private func makeCodexTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("codex-native-parser-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func sessionMeta(
    id: String,
    sessionID: String? = nil,
    parentThread: String? = nil,
    historyEndOrdinal: Int? = nil,
    timestamp: String
  ) -> [String: Any] {
    var payload: [String: Any] = [
      "id": id,
      "model_provider": "openai",
      "creator_account_id": "account-must-not-leak",
      "creator_user_id": "user-must-not-leak",
    ]
    if let sessionID { payload["session_id"] = sessionID }
    if let parentThread { payload["parent_thread_id"] = parentThread }
    if let historyEndOrdinal {
      payload["history_base"] = [
        "thread_id": id,
        "end_ordinal_exclusive": historyEndOrdinal,
        "end_byte_offset": 500,
      ]
    }
    return [
      "timestamp": timestamp,
      "type": "session_meta",
      "payload": payload,
    ]
  }

  private func turnContext(
    model: String,
    modelProvider: String? = nil,
    timestamp: String
  ) -> [String: Any] {
    var payload: [String: Any] = ["model": model, "effort": "high"]
    if let modelProvider { payload["model_provider"] = modelProvider }
    return [
      "timestamp": timestamp,
      "type": "turn_context",
      "payload": payload,
    ]
  }

  private func tokenCount(
    timestamp: String,
    ordinal: Int? = nil,
    total: [String: Any],
    last: [String: Any]
  ) -> [String: Any] {
    var entry: [String: Any] = [
      "timestamp": timestamp,
      "type": "event_msg",
      "payload": [
        "type": "token_count",
        "info": [
          "total_token_usage": total,
          "last_token_usage": last,
          "last_usage_includes_reasoning": true,
          "model_context_window": 200_000,
        ],
        "rate_limits": ["limit_id": "codex"],
      ],
    ]
    if let ordinal { entry["ordinal"] = ordinal }
    return entry
  }

  private func usage(
    input: Int,
    cached: Int = 0,
    write: Int = 0,
    output: Int = 0,
    reasoning: Int = 0,
    total: Int? = nil
  ) -> [String: Any] {
    [
      "input_tokens": input,
      "cached_input_tokens": cached,
      "cache_write_input_tokens": write,
      "output_tokens": output,
      "reasoning_output_tokens": reasoning,
      "total_tokens": total ?? (input + output),
    ]
  }

  private func line(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  private func lines(_ objects: [[String: Any]]) throws -> String {
    try objects.map { try line($0) }.joined()
  }

  private func write(_ content: String, to url: URL) throws {
    try Data(content.utf8).write(to: url, options: [])
  }

  private func append(_ content: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(content.utf8))
  }

  private func isoDate(_ value: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = formatter.date(from: value) else {
      preconditionFailure("Invalid test timestamp: \(value)")
    }
    return date
  }
}
