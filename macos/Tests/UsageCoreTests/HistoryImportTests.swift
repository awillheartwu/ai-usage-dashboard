import Foundation
import SQLite3
import UsageCore
import XCTest

final class HistoryImportTests: XCTestCase {
  func testHistoryReadsOpenCodexUsageJSONLDeterministically() throws {
    let directory = try makeHistoryTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("usage.jsonl")

    let codexLine =
      #"{"timestamp":1700000000000,"provider":"openai","resolvedModel":"gpt-6-luna","sessionId":"sess-oc-1","status":200,"durationMs":1234,"firstOutputMs":120,"usage":{"inputTokens":1000,"cachedInputTokens":800,"cacheCreationInputTokens":25,"outputTokens":50,"reasoningOutputTokens":10}}"#
    let deepSeekLine =
      #"{"timestamp":"2023-11-15T00:00:00.000Z","provider":"ds4","model":"deepseek-v4-flash","status":"200","durationMs":"500","firstOutputMs":50,"usage":{"inputTokens":"100","prompt_cache_miss_tokens":40,"outputTokens":"8"}}"#
    let antigravityLine =
      #"{"timestamp":1700000001000,"provider":"google-antigravity","model":"gemini-4","usage":{"inputTokens":10,"cacheReadInputTokens":4,"outputTokens":2}}"#
    let otherLine = #"{"timestamp":1700000002000,"provider":"unknown","model":"mystery"}"#

    let content = [
      codexLine,
      deepSeekLine,
      antigravityLine,
      "",
      "{broken json",
      codexLine,
      otherLine,
    ].joined(separator: "\n")
    try content.write(to: file, atomically: true, encoding: .utf8)

    let firstRead = try History.read(oc: file, cc: nil)
    XCTAssertEqual(firstRead.count, 5)
    XCTAssertEqual(Set(firstRead.map(\.id)).count, 5)
    XCTAssertTrue(firstRead.allSatisfy { $0.id.hasPrefix("oc-") })
    XCTAssertTrue(firstRead.allSatisfy { $0.source == "oc" })

    let codexEvents = firstRead.filter { $0.session == "sess-oc-1" }
    XCTAssertEqual(codexEvents.count, 2)
    XCTAssertEqual(Set(codexEvents.map(\.id)).count, 2)
    let codex = try XCTUnwrap(codexEvents.first)
    XCTAssertEqual(codex.time, Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(codex.provider, "Codex")
    XCTAssertEqual(codex.model, "gpt-6-luna")
    XCTAssertEqual(codex.input, 1_000)
    XCTAssertEqual(codex.cached, 800)
    XCTAssertEqual(codex.output, 50)
    XCTAssertEqual(codex.write, 25)
    XCTAssertEqual(codex.reasoning, 10)
    XCTAssertEqual(codex.duration, 1_234)
    XCTAssertEqual(codex.first, 120)
    XCTAssertEqual(codex.status, 200)
    XCTAssertNil(codex.cost)
    XCTAssertNil(codex.currency)

    let deepSeek = try XCTUnwrap(firstRead.first { $0.model == "deepseek-v4-flash" })
    XCTAssertEqual(deepSeek.time, Date(timeIntervalSince1970: 1_700_006_400))
    XCTAssertEqual(deepSeek.provider, "DeepSeek")
    XCTAssertEqual(deepSeek.session, "")
    XCTAssertEqual(deepSeek.input, 100)
    XCTAssertEqual(deepSeek.cached, 60)
    XCTAssertEqual(deepSeek.output, 8)
    XCTAssertNil(deepSeek.write)
    XCTAssertEqual(deepSeek.duration, 500)
    XCTAssertEqual(deepSeek.first, 50)
    XCTAssertEqual(deepSeek.status, 200)

    let antigravity = try XCTUnwrap(firstRead.first { $0.model == "gemini-4" })
    XCTAssertEqual(antigravity.provider, "Antigravity")
    XCTAssertEqual(antigravity.input, 10)
    XCTAssertEqual(antigravity.cached, 4)
    XCTAssertEqual(antigravity.output, 2)
    XCTAssertNil(antigravity.duration)
    XCTAssertNil(antigravity.first)
    XCTAssertNil(antigravity.status)

    let other = try XCTUnwrap(firstRead.first { $0.model == "mystery" })
    XCTAssertEqual(other.provider, "Other")
    XCTAssertEqual(other.input, 0)
    XCTAssertNil(other.cached)
    XCTAssertEqual(other.output, 0)

    let secondRead = try History.read(oc: file, cc: nil)
    XCTAssertEqual(firstRead, secondRead)

    let appended =
      #"{"timestamp":1700000003000,"provider":"openai","model":"gpt-new","usage":{"inputTokens":1,"outputTokens":1}}"#
    try (content + "\n" + appended + "\n").write(to: file, atomically: true, encoding: .utf8)
    let afterAppend = try History.read(oc: file, cc: nil)
    XCTAssertEqual(afterAppend.count, 6)
    let originalIDs = Set(firstRead.map(\.id))
    let afterAppendIDs = Set(afterAppend.map(\.id))
    XCTAssertTrue(originalIDs.isSubset(of: afterAppendIDs))
  }

  func testHistoryReadsCCSwitchAntigravityRowsAndMapsFields() throws {
    let directory = try makeHistoryTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("cc-switch.db")

    try makeHistorySQLiteDatabase(
      at: database,
      sql: """
        CREATE TABLE proxy_request_logs (
          request_id TEXT PRIMARY KEY,
          app_type TEXT NOT NULL,
          provider_id TEXT,
          created_at INTEGER NOT NULL,
          model TEXT NOT NULL,
          request_model TEXT,
          input_tokens INTEGER NOT NULL DEFAULT 0,
          output_tokens INTEGER NOT NULL DEFAULT 0,
          cache_read_tokens INTEGER NOT NULL DEFAULT 0,
          cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
          total_cost_usd TEXT NOT NULL DEFAULT '0',
          latency_ms INTEGER,
          first_token_ms INTEGER,
          status_code INTEGER,
          session_id TEXT
        );
        INSERT INTO proxy_request_logs VALUES
          ('r1','agy','_agy_session',1700000100,'gemini-4-neon-high','gemini-4-neon-high',100,40,500,20,'0.5',1000,200,200,'sess-1'),
          ('r2','agy','_agy_session',1700000200,'','gemini-4-carbon-medium',200,10,0,0,'0',NULL,50,429,NULL),
          ('r3','codex','_codex_session',1700000150,'gpt-6','gpt-6',999,99,900,0,'1.0',100,10,200,'sess-3'),
          ('r4','agy','_agy_session',1700000300,'',NULL,10,1,30,5,'bad',5,0,NULL,'sess-4');
        """)

    let firstRead = try History.read(oc: nil, cc: database)
    XCTAssertEqual(firstRead.count, 3)
    XCTAssertTrue(firstRead.allSatisfy { $0.provider == "Antigravity" && $0.source == "cc" })
    XCTAssertEqual(Set(firstRead.map(\.id)).count, 3)
    XCTAssertTrue(firstRead.allSatisfy { $0.id.hasPrefix("cc-") })

    let first = firstRead[0]
    XCTAssertEqual(first.time, Date(timeIntervalSince1970: 1_700_000_100))
    XCTAssertEqual(first.model, "gemini-4-neon-high")
    XCTAssertEqual(first.session, "sess-1")
    XCTAssertEqual(first.input, 620)
    XCTAssertEqual(first.cached, 500)
    XCTAssertEqual(first.write, 20)
    XCTAssertEqual(first.output, 40)
    XCTAssertEqual(first.duration, 1_000)
    XCTAssertEqual(first.first, 200)
    XCTAssertEqual(first.status, 200)
    XCTAssertEqual(first.cost, 0.5)
    XCTAssertEqual(first.currency, "USD")
    XCTAssertNil(first.reasoning)
    XCTAssertNil(first.account)

    let second = firstRead[1]
    XCTAssertEqual(second.time, Date(timeIntervalSince1970: 1_700_000_200))
    XCTAssertEqual(second.model, "gemini-4-carbon-medium")
    XCTAssertEqual(second.session, "")
    XCTAssertEqual(second.input, 200)
    XCTAssertEqual(second.cached, 0)
    XCTAssertEqual(second.write, 0)
    XCTAssertEqual(second.output, 10)
    XCTAssertNil(second.duration)
    XCTAssertEqual(second.first, 50)
    XCTAssertEqual(second.status, 429)
    XCTAssertEqual(second.cost, 0)
    XCTAssertEqual(second.currency, "USD")

    let third = firstRead[2]
    XCTAssertEqual(third.model, "-")
    XCTAssertEqual(third.session, "sess-4")
    XCTAssertEqual(third.input, 45)
    XCTAssertEqual(third.cached, 30)
    XCTAssertEqual(third.write, 5)
    XCTAssertEqual(third.output, 1)
    XCTAssertEqual(third.duration, 5)
    XCTAssertEqual(third.first, 0)
    XCTAssertNil(third.status)
    XCTAssertNil(third.cost)
    XCTAssertNil(third.currency)

    XCTAssertEqual(firstRead, try History.read(oc: nil, cc: database))
  }

  func testHistoryReadsCCSwitchWithoutRequestIDAndDisambiguatesDuplicates() throws {
    let directory = try makeHistoryTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("legacy.db")

    try makeHistorySQLiteDatabase(
      at: database,
      sql: """
        CREATE TABLE proxy_request_logs (
          app_type TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          model TEXT NOT NULL,
          request_model TEXT,
          input_tokens INTEGER NOT NULL DEFAULT 0,
          output_tokens INTEGER NOT NULL DEFAULT 0,
          cache_read_tokens INTEGER NOT NULL DEFAULT 0,
          cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
          total_cost_usd TEXT NOT NULL DEFAULT '0',
          latency_ms INTEGER,
          first_token_ms INTEGER,
          status_code INTEGER,
          session_id TEXT
        );
        INSERT INTO proxy_request_logs VALUES
          ('agy',1700000400,'gemini-4',NULL,10,2,3,1,'0',100,20,200,'dup'),
          ('agy',1700000400,'gemini-4',NULL,10,2,3,1,'0',100,20,200,'dup'),
          ('agy',1700000500,'gemini-4',NULL,20,4,0,0,'0',200,30,200,'later');
        """)

    let firstRead = try History.read(oc: nil, cc: database)
    XCTAssertEqual(firstRead.count, 3)
    XCTAssertEqual(Set(firstRead.map(\.id)).count, 3)
    XCTAssertEqual(firstRead.filter { $0.session == "dup" }.count, 2)
    XCTAssertTrue(firstRead.allSatisfy { $0.id.hasPrefix("cc-") })
    XCTAssertEqual(firstRead[0].input, 14)
    XCTAssertEqual(firstRead[1].input, 14)
    XCTAssertEqual(firstRead[2].input, 20)
    XCTAssertEqual(firstRead, try History.read(oc: nil, cc: database))
  }

  func testHistoryReadsCommittedWALDataAndHandlesOptionalMissingInputs() throws {
    let directory = try makeHistoryTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("wal.db")

    let writer = try makeHistoryOpenSQLiteWriter(
      at: database,
      sql: """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE proxy_request_logs (
          app_type TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          model TEXT NOT NULL,
          request_model TEXT,
          input_tokens INTEGER NOT NULL DEFAULT 0,
          output_tokens INTEGER NOT NULL DEFAULT 0,
          cache_read_tokens INTEGER NOT NULL DEFAULT 0,
          cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
          total_cost_usd TEXT NOT NULL DEFAULT '0',
          latency_ms INTEGER,
          first_token_ms INTEGER,
          status_code INTEGER,
          session_id TEXT
        );
        INSERT INTO proxy_request_logs VALUES
          ('agy',1700000600,'gemini-wal',NULL,12,3,7,2,'0.1',400,80,200,'wal-session');
        """)
    defer { sqlite3_close(writer) }

    XCTAssertTrue(FileManager.default.fileExists(atPath: database.path + "-wal"))
    let events = try History.read(oc: nil, cc: database)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].model, "gemini-wal")
    XCTAssertEqual(events[0].input, 21)
    XCTAssertEqual(events[0].cached, 7)
    XCTAssertEqual(events[0].write, 2)

    XCTAssertEqual(try History.read(oc: nil, cc: nil), [])
    let missing = directory.appendingPathComponent("missing.jsonl")
    XCTAssertEqual(
      try History.read(oc: missing, cc: directory.appendingPathComponent("missing.db")), [])
  }

  func testHistoryReportsMissingOrIncompatibleCCSwitchSchema() throws {
    let directory = try makeHistoryTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let noTable = directory.appendingPathComponent("empty.db")
    try makeHistorySQLiteDatabase(at: noTable, sql: "CREATE TABLE unrelated (id INTEGER);")
    XCTAssertThrowsError(try History.read(oc: nil, cc: noTable))

    let incomplete = directory.appendingPathComponent("incomplete.db")
    try makeHistorySQLiteDatabase(
      at: incomplete,
      sql: """
        CREATE TABLE proxy_request_logs (
          request_id TEXT PRIMARY KEY,
          app_type TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          model TEXT NOT NULL,
          request_model TEXT,
          input_tokens INTEGER NOT NULL DEFAULT 0,
          output_tokens INTEGER NOT NULL DEFAULT 0,
          cache_read_tokens INTEGER NOT NULL DEFAULT 0,
          cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
          total_cost_usd TEXT NOT NULL DEFAULT '0',
          latency_ms INTEGER,
          first_token_ms INTEGER,
          status_code INTEGER
        );
        """)
    XCTAssertThrowsError(try History.read(oc: nil, cc: incomplete))

    let corrupt = directory.appendingPathComponent("corrupt.db")
    try Data("not a sqlite database".utf8).write(to: corrupt)
    XCTAssertThrowsError(try History.read(oc: nil, cc: corrupt))
  }

  private func makeHistoryTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ai-usage-history-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeHistorySQLiteDatabase(at url: URL, sql: String) throws {
    let database = try makeHistoryOpenSQLiteWriter(at: url, sql: sql)
    sqlite3_close(database)
  }

  private func makeHistoryOpenSQLiteWriter(at url: URL, sql: String) throws -> OpaquePointer {
    var optionalDatabase: OpaquePointer?
    let openResult = sqlite3_open_v2(
      url.path,
      &optionalDatabase,
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
      nil
    )
    guard openResult == SQLITE_OK, let database = optionalDatabase else {
      if let optionalDatabase { sqlite3_close(optionalDatabase) }
      throw NSError(domain: "HistoryImportTests.sqlite", code: Int(openResult))
    }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
      sqlite3_close(database)
      throw NSError(domain: "HistoryImportTests.sqlite", code: 1)
    }
    return database
  }
}
