import Foundation
import SQLite3
import XCTest

@testable import UsageCore

final class CodexNativeTelemetryTests: XCTestCase {
  private let home = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private var file: URL { home.appendingPathComponent(".codex/sessions/rollout.jsonl") }
  private var logs: URL { home.appendingPathComponent(".codex/logs_2.sqlite") }
  private let t = Int64(Date().timeIntervalSince1970) - 60
  private let usage = #"{"input_tokens":100,"output_tokens":20,"total_tokens":120}"#
  private var start: String {
    """
    {"type":"session_meta","payload":{"id":"session","model":"model"}}
    {"timestamp":\(t),"type":"event_msg","payload":{"type":"task_started"}}

    """
  }
  private var record: String {
    """
    {"timestamp":\(t+5),"type":"token_usage_record","payload":{"response_id":"resp_0123456789abcdef00","thread_id":"session","model":"model","usage":\(usage),"thread_token_usage":\(usage)}}

    """
  }
  private var count: String {
    """
    {"timestamp":\(t+15),"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":\(usage),"total_token_usage":\(usage)}}}

    """
  }
  private var reasoning: String {
    """
    {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","id":"rs_0123456789abcdef11"},"started_at_ms":\(t*1000+1500)}}

    """
  }

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: home)
  }

  func testSmallAndLargeToolAndReasoningAcrossCursor() throws {
    let smallTool = """
      {"timestamp":\(t+4),"type":"response_item","payload":{"type":"custom_tool_call","id":"ctc_0123456789abcdef22","input":"short","internal_chat_message_metadata_passthrough":{"create_time":\(t+3)}}}

      """
    let largeTool = """
      {"timestamp":\(t+4),"type":"response_item","payload":{"type":"custom_tool_call","input":"\(String(repeating: "x", count: 9_000_000))","id":"ctc_0123456789abcdef22","internal_chat_message_metadata_passthrough":{"create_time":\(t+3)}}}

      """
    for (tool, includeReasoning) in [(smallTool, false), (largeTool, false), (largeTool, true)] {
      var cursor = Cursor()
      try Data((start + (includeReasoning ? reasoning : "") + tool).utf8).write(to: file)
      XCTAssertTrue(try Codex.read(file, cursor: &cursor).isEmpty)
      let handle = try FileHandle(forWritingTo: file)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data((record + count).utf8))
      try handle.close()
      let result = try Codex.readDetailed(file, cursor: &cursor)
      XCTAssertEqual(result.events.count, 1)
      XCTAssertEqual(result.timingHints.first?.stem, "0123456789abcdef")
      XCTAssertEqual(result.events.first?.duration, 5000)
      XCTAssertEqual(result.events.first?.first, includeReasoning ? 1500 : 3000)
      XCTAssertEqual(result.events.first?.output, 20)
    }
  }

  private func sql(_ query: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    XCTAssertEqual(sqlite3_open(logs.path, &db), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(db, query, nil, nil, nil), SQLITE_OK)
  }
  private var sampling: String {
    """
    CREATE TABLE logs(id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, thread_id TEXT, target TEXT, file TEXT, feedback_log_body TEXT);
    INSERT INTO logs VALUES(1,\(t),200000000,'session','feedback_tags','core/src/session/turn.rs','try_run_sampling_request{model="model" private-marker');
    """
  }
  private var output: String {
    """
    INSERT INTO logs VALUES(2,\(t),300000000,'session','codex_core::stream_events_utils','','handle_output_item_done Output item item_type="message" item_id="msg_0123456789abcdef"');
    INSERT INTO logs VALUES(3,\(t+1),100000000,'session','codex_core::stream_events_utils','','Output item item_type="reasoning" item_id="rs_0123456789abcdef"');
    """
  }

  func testReadOnlyCursorAndTruncation() throws {
    var cursor = CodexLogsCursor()
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: logs.path))
    try sql(sampling)
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertEqual(cursor.lastLogID, 1)
    try sql(output)
    let before = try Data(contentsOf: logs)
    let sample = try XCTUnwrap(CodexLogs.read(logs, cursor: &cursor, since: 0).values.first)
    XCTAssertEqual(sample.first, (t + 1) * 1000 + 100)
    XCTAssertEqual(cursor.lastLogID, 3)
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertEqual(before, try Data(contentsOf: logs))
    XCTAssertFalse(
      String(decoding: try JSONEncoder().encode(cursor), as: UTF8.self).contains("private-marker"))
    try sql("DELETE FROM logs")
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertEqual(cursor.lastLogID, 0)
    XCTAssertTrue(cursor.starts.isEmpty)
  }

  func testRolloutFirst() async throws { try await calibrate(logsFirst: false) }
  func testLogsFirst() async throws { try await calibrate(logsFirst: true) }

  private func calibrate(logsFirst: Bool) async throws {
    let directory = home.appendingPathComponent("store")
    let store = try Store(directory: directory)
    try sql(sampling)
    let data = Data((start + reasoning + record + count).utf8)
    if logsFirst { try sql(output) } else { try data.write(to: file) }
    _ = try await store.scan(home: home)
    if logsFirst { try data.write(to: file) } else { try sql(output) }
    let reopened = try Store(directory: directory)
    _ = try await reopened.scan(home: home)
    let events = try await reopened.events(from: .distantPast, to: .distantFuture)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.duration, 4800)
    XCTAssertEqual(events.first?.first, 900)
    let watched = await reopened.recent
    XCTAssertFalse(watched.contains { $0.lastPathComponent.hasPrefix("logs_2") })
  }

  func testForceKeepsTwoFastRequestsWithIdenticalUsage() async throws {
    let store = try Store(directory: home.appendingPathComponent("store"))
    let next = record.replacingOccurrences(of: "resp_0123", with: "resp_4567")
      .replacingOccurrences(of: "\(t+5)", with: "\(t+6)")
      .replacingOccurrences(
        of: #""thread_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}"#,
        with: #""thread_token_usage":{"input_tokens":200,"output_tokens":40,"total_tokens":240}"#)
    try Data((start + record + next).utf8).write(to: file)
    _ = try await store.scan(home: home, force: true)
    let events = try await store.events(from: .distantPast, to: .distantFuture)
    XCTAssertEqual(events.count, 2)
  }

  func testRepeatedForceUpgradesInPlace() async throws {
    let store = try Store(directory: home.appendingPathComponent("store"))
    try Data((start + count).utf8).write(to: file)
    _ = try await store.scan(home: home)
    let old = try await store.events(from: .distantPast, to: .distantFuture)
    try Data((start + reasoning + record + count).utf8).write(to: file)
    for _ in 0..<2 {
      _ = try await store.scan(home: home, force: true)
      let events = try await store.events(from: .distantPast, to: .distantFuture)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events.first?.id, old.first?.id)
      XCTAssertEqual(events.first?.duration, 5000)
      XCTAssertEqual(events.first?.first, 1500)
    }
  }

  func testArchiveMovePreservesLegacyLink() async throws {
    let directory = home.appendingPathComponent("store")
    let store = try Store(directory: directory)
    try Data((start + count).utf8).write(to: file)
    _ = try await store.scan(home: home)
    let old = try await store.events(from: .distantPast, to: .distantFuture)
    let id = try XCTUnwrap(old.first?.id)
    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(directory.appendingPathComponent("usage.sqlite").path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(
      sqlite3_exec(db, "INSERT INTO links VALUES('\(id)','fixture')", nil, nil, nil), SQLITE_OK)
    try Data((start + reasoning + record + count).utf8).write(to: file)
    let archive = home.appendingPathComponent(".codex/archived_sessions")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: file, to: archive.appendingPathComponent(file.lastPathComponent))
    _ = try await store.scan(home: home)
    let events = try await store.events(from: .distantPast, to: .distantFuture)
    XCTAssertEqual(events.map(\.id), [id])
    XCTAssertEqual(events.first?.duration, 5000)
    XCTAssertEqual(events.first?.first, 1500)
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    XCTAssertEqual(
      sqlite3_prepare_v2(
        db, "SELECT 1 FROM links WHERE native='\(id)' AND imported='fixture'", -1, &statement, nil),
      SQLITE_OK)
    XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
  }

  func testSameUsageDistinctTotalsUpgradeTwice() async throws {
    let store = try Store(directory: home.appendingPathComponent("store"))
    let total = #"{"input_tokens":200,"output_tokens":40,"total_tokens":240}"#
    let secondCount = count.replacingOccurrences(of: "\(t+15)", with: "\(t+25)")
      .replacingOccurrences(
        of: "\"total_token_usage\":" + usage, with: "\"total_token_usage\":" + total)
    let secondRecord = record.replacingOccurrences(of: "\(t+5)", with: "\(t+20)")
      .replacingOccurrences(
        of: "\"thread_token_usage\":" + usage, with: "\"thread_token_usage\":" + total
      )
      .replacingOccurrences(of: "resp_0123", with: "resp_4567")
    let secondReasoning = reasoning.replacingOccurrences(of: "rs_0123", with: "rs_4567")
      .replacingOccurrences(of: "\(t*1000+1500)", with: "\(t*1000+17000)")
    try Data((start + count + secondCount).utf8).write(to: file)
    _ = try await store.scan(home: home)
    let old = try await store.events(from: .distantPast, to: .distantFuture)
    XCTAssertEqual(old.count, 2)
    try Data(
      (start + reasoning + record + count + secondReasoning + secondRecord + secondCount).utf8
    ).write(to: file)
    for _ in 0..<2 {
      _ = try await store.scan(home: home, force: true)
      let events = try await store.events(from: .distantPast, to: .distantFuture)
      XCTAssertEqual(events.map(\.id), old.map(\.id))
      XCTAssertEqual(events.map(\.duration), [20000, 5000])
      XCTAssertEqual(events.map(\.first), [17000, 1500])
    }
  }

  func testDelayedCountMergesExactLegacyOutsideFallbackWindow() async throws {
    let store = try Store(directory: home.appendingPathComponent("store"))
    let delayed = count.replacingOccurrences(of: "\(t+15)", with: "\(t+700)")
    try Data((start + delayed).utf8).write(to: file)
    _ = try await store.scan(home: home)
    let old = try await store.events(from: .distantPast, to: .distantFuture)
    try Data((start + reasoning + record).utf8).write(to: file)
    _ = try await store.scan(home: home, force: true)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(delayed.utf8))
    try handle.close()
    _ = try await store.scan(home: home)
    let events = try await store.events(from: .distantPast, to: .distantFuture)
    XCTAssertEqual(events.map(\.id), old.map(\.id))
    XCTAssertEqual(events.first?.duration, 5000)
    XCTAssertEqual(events.first?.first, 1500)
  }

  func testWALWithoutSharedMemoryLeavesDirectoryUntouched() throws {
    let writer = home.appendingPathComponent("writer.sqlite")
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open(writer.path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    let setup = "PRAGMA journal_mode=WAL;" + sampling + "PRAGMA wal_checkpoint(TRUNCATE);"
    XCTAssertEqual(sqlite3_exec(db, setup, nil, nil, nil), SQLITE_OK)
    let main = try Data(contentsOf: writer)
    try main.write(to: logs)
    let wal = URL(fileURLWithPath: logs.path + "-wal")
    let shm = logs.path + "-shm"
    var cursor = CodexLogsCursor()
    XCTAssertEqual(main[18], 2)
    XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertEqual(cursor.lastLogID, 1)
    XCTAssertEqual(try Data(contentsOf: logs), main)
    XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: shm))

    // Orphan -shm without -wal must still use immutable mode and never create -wal.
    let staleShm = Data([0, 1, 2, 3])
    try staleShm.write(to: URL(fileURLWithPath: shm))
    var shmCursor = CodexLogsCursor()
    XCTAssertTrue(CodexLogs.read(logs, cursor: &shmCursor, since: 0).isEmpty)
    XCTAssertEqual(shmCursor.lastLogID, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: shm)), staleShm)
    try FileManager.default.removeItem(atPath: shm)

    // Capture a committed WAL before the last writer closes and checkpoints it.
    XCTAssertEqual(sqlite3_exec(db, output, nil, nil, nil), SQLITE_OK)
    let frames = try Data(contentsOf: URL(fileURLWithPath: writer.path + "-wal"))
    try frames.write(to: wal)
    let result = CodexLogs.read(logs, cursor: &cursor, since: 0)
    XCTAssertEqual(result.values.first?.first, (t + 1) * 1000 + 100)
    XCTAssertEqual(cursor.lastLogID, 3)
    XCTAssertNotNil(cursor.snapshotFingerprint)
    XCTAssertTrue(CodexLogs.read(logs, cursor: &cursor, since: 0).isEmpty)
    XCTAssertEqual(try Data(contentsOf: logs), main)
    XCTAssertEqual(try Data(contentsOf: wal), frames)
    XCTAssertFalse(FileManager.default.fileExists(atPath: shm))
  }

  func testCustomProviderUUIDResponsesFallBackToItemCompletedStartedAt() throws {
    let lines = [
      #"{"timestamp":"2026-04-01T10:00:00.000Z","type":"session_meta","payload":{"id":"ds-uuid","model_provider":"deepseek","model":"deepseek-v4-flash"}}"#,
      #"{"timestamp":"2026-04-01T10:00:00.100Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"msg_u1"},"started_at_ms":1775037600100,"completed_at_ms":1775037600100}}"#,
      #"{"timestamp":"2026-04-01T10:00:01.300Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","id":"bf6dc032-7a00-4832-bafe-211567c6e573"},"started_at_ms":1775037601100,"completed_at_ms":1775037601300}}"#,
      #"{"timestamp":"2026-04-01T10:00:01.340Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","id":"4485b251-ec8c-4687-a216-86acb5f2dbd2"},"started_at_ms":1775037601305,"completed_at_ms":1775037601340}}"#,
      #"{"timestamp":"2026-04-01T10:00:01.350Z","type":"token_usage_record","payload":{"response_id":"9361cc3d-0935-4f53-93e1-c9766b13925b","model":"deepseek-v4-flash","usage":{"input_tokens":1000,"output_tokens":16,"reasoning_output_tokens":13,"total_tokens":1016},"thread_token_usage":{"input_tokens":1000,"output_tokens":16,"total_tokens":1016}}}"#,
    ].joined(separator: "\n") + "\n"
    let file = home.appendingPathComponent(".codex/sessions/2026/04/01/rollout-ds.jsonl")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(lines.utf8).write(to: file)

    var cursor = Cursor()
    let events = try Codex.read(file, cursor: &cursor)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].provider, "DeepSeek")
    XCTAssertEqual(events[0].duration, 1250)
    XCTAssertEqual(events[0].first, 1000)
  }
}
