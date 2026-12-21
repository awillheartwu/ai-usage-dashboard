import Foundation
import SQLite3
import XCTest

@testable import UsageCore

final class AGYTests: XCTestCase {
  func testReadsNativeGenerationWithCacheTimingAndZeroIndex() throws {
    let fixture = try AGYTestFixture()
    defer { fixture.cleanup() }

    try fixture.insertStep(
      idx: 1,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_698_559,
        nanos: 933_800_000,
        generationIndex: 0,
        includeGenerationIndexField: false,
        sourceSession: "source-session-1",
        unknown: AGYTestProto.varintField(98, 7) + AGYTestProto.fixed64Field(99)
      )
    )
    try fixture.insertGeneration(
      idx: 0,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(
          uncached: 18_446,
          output: 296,
          cacheWrite: 100,
          cacheRead: 148,
          extra: AGYTestProto.varintField(6, 24) + AGYTestProto.fixed32Field(77)
        ),
        first: AGYTestProto.duration(seconds: 1, nanos: 500_000_000),
        streaming: AGYTestProto.duration(seconds: 2, nanos: 250_000_000),
        modelName: "gemini-4-neon",
        modelID: "Gemini Neon (High)",
        extra: AGYTestProto.bytesField(1, Data(repeating: 0x41, count: 4_096)),
        topExtra: AGYTestProto.bytesField(8, Data([1, 2, 3]))
      )
    )

    var cursor = Cursor()
    let events = try AGY.read(fixture.url, cursor: &cursor)

    XCTAssertEqual(events.count, 1)
    let event = try XCTUnwrap(events.first)
    XCTAssertEqual(event.provider, "Antigravity")
    XCTAssertEqual(event.model, "gemini-4-neon")
    XCTAssertEqual(event.session, "source-session-1")
    XCTAssertEqual(event.id, "agy:source-session-1:0")
    XCTAssertEqual(event.input, 18_694)
    XCTAssertEqual(event.cached, 148)
    XCTAssertEqual(event.write, 100)
    XCTAssertEqual(event.output, 296)
    XCTAssertEqual(event.first, 1_500)
    XCTAssertEqual(event.duration, 3_750)
    XCTAssertEqual(event.time.timeIntervalSince1970, 1_797_698_559.9338, accuracy: 0.000_001)
    XCTAssertNil(event.account)
    XCTAssertNil(event.status)
    XCTAssertNil(event.cost)
    XCTAssertEqual(event.source, "native")
    XCTAssertEqual(cursor.offset, 1)
    XCTAssertFalse(cursor.state.isEmpty)

    let savedOffset = cursor.offset
    let savedState = cursor.state
    XCTAssertTrue(try AGY.read(fixture.url, cursor: &cursor).isEmpty)
    XCTAssertEqual(cursor.offset, savedOffset)
    XCTAssertEqual(cursor.state, savedState)

    var freshCursor = Cursor()
    let replay = try AGY.read(fixture.url, cursor: &freshCursor)
    XCTAssertEqual(replay, events)
  }

  func testModelFallbackAndIncrementalRead() throws {
    let fixture = try AGYTestFixture()
    defer { fixture.cleanup() }

    try fixture.insertStep(
      idx: 1,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_000,
        generationIndex: 0,
        sourceSession: "session-fallback"
      )
    )
    try fixture.insertGeneration(
      idx: 0,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 100, output: 20, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: nil,
        modelID: "Gemini 4 Hydrogen (High)"
      )
    )

    var cursor = Cursor()
    let firstRead = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(firstRead.count, 1)
    let first = try XCTUnwrap(firstRead.first)
    XCTAssertEqual(first.model, "Gemini 4 Hydrogen (High)")
    XCTAssertEqual(first.input, 100)
    XCTAssertEqual(first.cached, 0)
    XCTAssertNil(first.write)
    XCTAssertEqual(first.output, 20)
    XCTAssertNil(first.first)
    XCTAssertNil(first.duration)
    XCTAssertEqual(cursor.offset, 1)

    try fixture.insertStep(
      idx: 2,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_010,
        generationIndex: 1,
        sourceSession: "session-fallback"
      )
    )
    try fixture.insertGeneration(
      idx: 1,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 50, output: 5, cacheWrite: nil, cacheRead: 10),
        first: nil,
        streaming: nil,
        modelName: nil,
        modelID: nil
      )
    )

    let secondRead = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(secondRead.count, 1)
    let second = try XCTUnwrap(secondRead.first)
    XCTAssertEqual(second.id, "agy:session-fallback:1")
    XCTAssertEqual(second.model, "-")
    XCTAssertEqual(second.input, 60)
    XCTAssertEqual(second.cached, 10)
    XCTAssertEqual(cursor.offset, 2)

    try fixture.insertStep(
      idx: 3,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_020,
        generationIndex: 2,
        sourceSession: "session-fallback"
      )
    )
    try fixture.insertGeneration(
      idx: 2,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 5, output: 1, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: "gemini-4-neon",
        modelID: "gemini-4-neon-high"
      )
    )

    let thirdRead = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(thirdRead.count, 1)
    XCTAssertEqual(try XCTUnwrap(thirdRead.first).model, "gemini-4-neon-high")
    XCTAssertEqual(cursor.offset, 3)

    var freshCursor = Cursor()
    let all = try AGY.read(fixture.url, cursor: &freshCursor)
    XCTAssertEqual(
      all.map(\.id),
      ["agy:session-fallback:0", "agy:session-fallback:1", "agy:session-fallback:2"]
    )
    XCTAssertEqual(all[0], first)
    XCTAssertEqual(all[1], second)
    XCTAssertEqual(all[2], try XCTUnwrap(thirdRead.first))
  }

  func testInheritedSourceSessionGetsStableIDAcrossDatabases() throws {
    let firstFixture = try AGYTestFixture(fileName: "parent.db")
    defer { firstFixture.cleanup() }
    let secondFixture = try AGYTestFixture(fileName: "child.db")
    defer { secondFixture.cleanup() }

    func populate(_ fixture: AGYTestFixture) throws {
      try fixture.insertStep(
        idx: 4,
        status: 3,
        metadata: AGYTestProto.stepMetadata(
          seconds: 1_797_700_100,
          generationIndex: 7,
          sourceSession: "shared-parent-session"
        )
      )
      try fixture.insertGeneration(
        idx: 7,
        data: AGYTestProto.generation(
          usage: AGYTestProto.usage(uncached: 10, output: 2, cacheWrite: nil, cacheRead: 3),
          first: AGYTestProto.duration(seconds: 1),
          streaming: AGYTestProto.duration(seconds: 1),
          modelName: "gemini-4-neon",
          modelID: "Gemini Neon (High)"
        )
      )
    }

    try populate(firstFixture)
    try populate(secondFixture)

    var firstCursor = Cursor()
    var secondCursor = Cursor()
    let firstEvent = try XCTUnwrap(try AGY.read(firstFixture.url, cursor: &firstCursor).first)
    let secondEvent = try XCTUnwrap(try AGY.read(secondFixture.url, cursor: &secondCursor).first)
    XCTAssertEqual(firstEvent.id, "agy:shared-parent-session:7")
    XCTAssertEqual(secondEvent.id, firstEvent.id)
    XCTAssertEqual(firstEvent.session, "shared-parent-session")
    XCTAssertEqual(secondEvent.session, "shared-parent-session")
  }

  func testPendingStatusAndMissingGenerationAreRetried() throws {
    let fixture = try AGYTestFixture()
    defer { fixture.cleanup() }

    try fixture.insertStep(
      idx: 1,
      status: 2,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_200, generationIndex: 0, sourceSession: "retry")
    )
    try fixture.insertGeneration(
      idx: 0,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 10, output: 1, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: "gemini-4-neon",
        modelID: nil
      )
    )
    try fixture.insertStep(
      idx: 2,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_210, generationIndex: 1, sourceSession: "retry")
    )
    try fixture.insertGeneration(
      idx: 1,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 20, output: 2, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: "gemini-4-neon",
        modelID: nil
      )
    )
    try fixture.insertStep(
      idx: 3,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_700_220, generationIndex: 2, sourceSession: "retry")
    )

    var cursor = Cursor()
    let firstRead = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(firstRead.map(\.id), ["agy:retry:1"])
    XCTAssertEqual(cursor.offset, 3)

    try fixture.updateStatus(idx: 1, status: 3)
    try fixture.insertGeneration(
      idx: 2,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 30, output: 3, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: "gemini-4-neon",
        modelID: nil
      )
    )

    let secondRead = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(secondRead.map(\.id), ["agy:retry:0", "agy:retry:2"])
    XCTAssertEqual(cursor.offset, 3)

    XCTAssertTrue(try AGY.read(fixture.url, cursor: &cursor).isEmpty)
  }

  func testDurationValidityAndMillisecondConversion() throws {
    let fixture = try AGYTestFixture()
    defer { fixture.cleanup() }

    let durations: [(first: Data?, streaming: Data?)] = [
      (
        AGYTestProto.duration(seconds: 1, nanos: 500_000_999),
        AGYTestProto.duration(seconds: 2, nanos: 1)
      ),
      (AGYTestProto.duration(seconds: 0, nanos: 900_000_000), nil),
      (nil, AGYTestProto.duration(seconds: 0, nanos: 500_000_000)),
      (Data(), Data()),
      (AGYTestProto.varintField(1, UInt64(bitPattern: -1)), AGYTestProto.duration(seconds: 1)),
    ]

    for (offset, duration) in durations.enumerated() {
      let idx = Int64(offset + 1)
      try fixture.insertStep(
        idx: idx,
        status: 3,
        metadata: AGYTestProto.stepMetadata(
          seconds: 1_797_701_000 + idx,
          generationIndex: idx - 1,
          sourceSession: "durations"
        )
      )
      try fixture.insertGeneration(
        idx: idx - 1,
        data: AGYTestProto.generation(
          usage: AGYTestProto.usage(uncached: 10, output: 10, cacheWrite: nil, cacheRead: nil),
          first: duration.first,
          streaming: duration.streaming,
          modelName: "gemini-4-neon",
          modelID: nil
        )
      )
    }

    var cursor = Cursor()
    let events = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(events.count, 5)
    XCTAssertEqual(events[0].first, 1_500)
    XCTAssertEqual(events[0].duration, 3_500)
    XCTAssertEqual(events[1].first, 900)
    XCTAssertNil(events[1].duration)
    XCTAssertNil(events[2].first)
    XCTAssertNil(events[2].duration)
    XCTAssertEqual(events[3].first, 0)
    XCTAssertEqual(events[3].duration, 0)
    XCTAssertNil(events[4].first)
    XCTAssertNil(events[4].duration)
  }

  func testWALCommittedDataIsVisibleAndSourceIsNotModified() throws {
    let fixture = try AGYTestFixture(fileName: "wal.db")
    defer { fixture.cleanup() }
    let walURL = URL(fileURLWithPath: fixture.url.path + "-wal")
    let shmURL = URL(fileURLWithPath: fixture.url.path + "-shm")

    var snapshotDirectory: URL?
    defer {
      if let snapshotDirectory {
        try? FileManager.default.removeItem(at: snapshotDirectory)
      }
    }

    do {
      let writer = try AGYTestConnection(path: fixture.url.path)
      try writer.exec("PRAGMA journal_mode=WAL")
      try writer.exec("PRAGMA wal_autocheckpoint=0")
      try writer.createSchema()
      try writer.insertStep(
        idx: 1,
        status: 3,
        metadata: AGYTestProto.stepMetadata(
          seconds: 1_797_702_000, generationIndex: 0, sourceSession: "wal-session")
      )
      try writer.insertGeneration(
        idx: 0,
        data: AGYTestProto.generation(
          usage: AGYTestProto.usage(uncached: 40, output: 4, cacheWrite: nil, cacheRead: 5),
          first: AGYTestProto.duration(seconds: 1),
          streaming: AGYTestProto.duration(seconds: 2),
          modelName: "gemini-4-neon",
          modelID: nil
        )
      )

      XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path))
      let databaseBefore = try Data(contentsOf: fixture.url)
      let walBefore = try Data(contentsOf: walURL)

      var cursor = Cursor()
      let events = try AGY.read(fixture.url, cursor: &cursor)
      XCTAssertEqual(events.map(\.id), ["agy:wal-session:0"])
      XCTAssertEqual(try Data(contentsOf: fixture.url), databaseBefore)
      XCTAssertEqual(try Data(contentsOf: walURL), walBefore)

      let copyDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("agy-wal-copy-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: copyDirectory, withIntermediateDirectories: true)
      snapshotDirectory = copyDirectory
      let copyURL = copyDirectory.appendingPathComponent("copy.db")
      try FileManager.default.copyItem(at: fixture.url, to: copyURL)
      try FileManager.default.copyItem(at: walURL, to: URL(fileURLWithPath: copyURL.path + "-wal"))

      var copyCursor = Cursor()
      let copiedEvents = try AGY.read(copyURL, cursor: &copyCursor)
      XCTAssertEqual(copiedEvents.map(\.id), ["agy:wal-session:0"])
      XCTAssertFalse(FileManager.default.fileExists(atPath: copyURL.path + "-shm"))

      writer.close()
    }

    if FileManager.default.fileExists(atPath: walURL.path) {
      try FileManager.default.removeItem(at: walURL)
    }
    if FileManager.default.fileExists(atPath: shmURL.path) {
      try FileManager.default.removeItem(at: shmURL)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))

    var closedCursor = Cursor()
    let closedEvents = try AGY.read(fixture.url, cursor: &closedCursor)
    XCTAssertEqual(closedEvents.map(\.id), ["agy:wal-session:0"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))
  }

  func testIncompatibleProtobufAndSchemaThrowWithoutAdvancingCursor() throws {
    let fixture = try AGYTestFixture()
    defer { fixture.cleanup() }

    try fixture.insertStep(
      idx: 1,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_703_000, generationIndex: 0, sourceSession: "compat")
    )
    try fixture.insertGeneration(
      idx: 0,
      data: AGYTestProto.generation(
        usage: AGYTestProto.usage(uncached: 1, output: 1, cacheWrite: nil, cacheRead: nil),
        first: nil,
        streaming: nil,
        modelName: "gemini-4-neon",
        modelID: nil
      )
    )

    var cursor = Cursor()
    let validEvents = try AGY.read(fixture.url, cursor: &cursor)
    XCTAssertEqual(validEvents.count, 1)
    let savedOffset = cursor.offset
    let savedState = cursor.state

    try fixture.insertStep(
      idx: 2,
      status: 3,
      metadata: AGYTestProto.stepMetadata(
        seconds: 1_797_703_010, generationIndex: 1, sourceSession: "compat")
    )
    try fixture.insertGeneration(idx: 1, data: Data([0x0A, 0x7F]))

    XCTAssertThrowsError(try AGY.read(fixture.url, cursor: &cursor)) { error in
      guard case AGYError.incompatible(let message) = error else {
        return XCTFail("Expected incompatible error, got \(error)")
      }
      XCTAssertTrue(message.contains("incompatible"))
    }
    XCTAssertEqual(cursor.offset, savedOffset)
    XCTAssertEqual(cursor.state, savedState)

    let invalidStepFixture = try AGYTestFixture(fileName: "invalid-step.db")
    defer { invalidStepFixture.cleanup() }
    try invalidStepFixture.insertStep(idx: 1, status: 3, metadata: Data([0xFF, 0xFF]))
    var invalidStepCursor = Cursor()
    XCTAssertThrowsError(try AGY.read(invalidStepFixture.url, cursor: &invalidStepCursor)) {
      error in
      guard case AGYError.incompatible = error else {
        return XCTFail("Expected incompatible error, got \(error)")
      }
    }
    XCTAssertEqual(invalidStepCursor.offset, 0)

    let unrelatedFixture = try AGYTestFixture(fileName: "unrelated.db", createSchema: false)
    defer { unrelatedFixture.cleanup() }
    try unrelatedFixture.execute("CREATE TABLE unrelated (value INTEGER)")
    var unrelatedCursor = Cursor()
    XCTAssertThrowsError(try AGY.read(unrelatedFixture.url, cursor: &unrelatedCursor)) { error in
      guard case AGYError.incompatible = error else {
        return XCTFail("Expected incompatible error, got \(error)")
      }
    }
    XCTAssertEqual(unrelatedCursor.offset, 0)
  }

  func testBusyDatabaseThrowsBusyWithoutChangingCursor() throws {
    let fixture = try AGYTestFixture(fileName: "busy.db")
    defer { fixture.cleanup() }

    let locker = try AGYTestConnection(path: fixture.url.path)
    defer { locker.close() }
    try locker.exec("BEGIN EXCLUSIVE")

    var cursor = Cursor()
    cursor.offset = 5
    cursor.state = "sentinel"
    XCTAssertThrowsError(try AGY.read(fixture.url, cursor: &cursor)) { error in
      XCTAssertEqual(error as? AGYError, .busy)
    }
    XCTAssertEqual(cursor.offset, 5)
    XCTAssertEqual(cursor.state, "sentinel")
  }

  func testMissingDatabaseThrowsAndKeepsCursor() throws {
    let missing = FileManager.default.temporaryDirectory
      .appendingPathComponent("agy-missing-\(UUID().uuidString).db")
    var cursor = Cursor()
    cursor.offset = 9
    cursor.state = "keep"
    XCTAssertThrowsError(try AGY.read(missing, cursor: &cursor)) { error in
      guard case AGYError.unavailable = error else {
        return XCTFail("Expected unavailable error, got \(error)")
      }
    }
    XCTAssertEqual(cursor.offset, 9)
    XCTAssertEqual(cursor.state, "keep")
  }
}

private final class AGYTestFixture {
  let directory: URL
  let url: URL

  init(fileName: String = "conversation.db", createSchema: Bool = true) throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("agy-fixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    url = directory.appendingPathComponent(fileName)
    let connection = try AGYTestConnection(path: url.path)
    if createSchema {
      try connection.createSchema()
    }
    connection.close()
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: directory)
  }

  func execute(_ sql: String) throws {
    let connection = try AGYTestConnection(path: url.path)
    defer { connection.close() }
    try connection.exec(sql)
  }

  func insertStep(idx: Int64, status: Int64, metadata: Data?) throws {
    let connection = try AGYTestConnection(path: url.path)
    defer { connection.close() }
    try connection.insertStep(idx: idx, status: status, metadata: metadata)
  }

  func insertGeneration(idx: Int64, data: Data) throws {
    let connection = try AGYTestConnection(path: url.path)
    defer { connection.close() }
    try connection.insertGeneration(idx: idx, data: data)
  }

  func updateStatus(idx: Int64, status: Int64) throws {
    let connection = try AGYTestConnection(path: url.path)
    defer { connection.close() }
    try connection.updateStatus(idx: idx, status: status)
  }
}

private final class AGYTestConnection {
  private var db: OpaquePointer?

  deinit {
    close()
  }

  init(path: String) throws {
    var database: OpaquePointer?
    let result = sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    guard result == SQLITE_OK, let database else {
      let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(result)"
      if let database { sqlite3_close_v2(database) }
      throw NSError(
        domain: "AGYTests", code: Int(result), userInfo: [NSLocalizedDescriptionKey: message])
    }
    db = database
    sqlite3_busy_timeout(database, 2_000)
  }

  func close() {
    if let db {
      sqlite3_close_v2(db)
      self.db = nil
    }
  }

  func createSchema() throws {
    try exec(
      """
      CREATE TABLE IF NOT EXISTS steps (
          idx INTEGER PRIMARY KEY,
          step_type INTEGER NOT NULL DEFAULT 0,
          status INTEGER NOT NULL DEFAULT 0,
          metadata BLOB
      );
      CREATE TABLE IF NOT EXISTS gen_metadata (
          idx INTEGER PRIMARY KEY,
          data BLOB,
          size INTEGER NOT NULL DEFAULT 0
      );
      """
    )
  }

  func exec(_ sql: String) throws {
    guard let db else { throw AGYTestError.closed }
    let result = sqlite3_exec(db, sql, nil, nil, nil)
    guard result == SQLITE_OK else {
      throw NSError(
        domain: "AGYTests",
        code: Int(result),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]
      )
    }
  }

  func insertStep(idx: Int64, status: Int64, metadata: Data?) throws {
    guard let db else { throw AGYTestError.closed }
    let statement = try prepare(
      "INSERT OR REPLACE INTO steps (idx, step_type, status, metadata) VALUES (?1, 15, ?2, ?3)",
      db: db)
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, idx)
    sqlite3_bind_int64(statement, 2, status)
    try bindData(metadata, to: statement, index: 3, db: db)
    try stepDone(statement, db: db)
  }

  func insertGeneration(idx: Int64, data: Data) throws {
    guard let db else { throw AGYTestError.closed }
    let statement = try prepare(
      "INSERT OR REPLACE INTO gen_metadata (idx, data, size) VALUES (?1, ?2, ?3)", db: db)
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, idx)
    try bindData(data, to: statement, index: 2, db: db)
    sqlite3_bind_int64(statement, 3, Int64(data.count))
    try stepDone(statement, db: db)
  }

  func updateStatus(idx: Int64, status: Int64) throws {
    guard let db else { throw AGYTestError.closed }
    let statement = try prepare("UPDATE steps SET status = ?1 WHERE idx = ?2", db: db)
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, status)
    sqlite3_bind_int64(statement, 2, idx)
    try stepDone(statement, db: db)
  }

  private func prepare(_ sql: String, db: OpaquePointer) throws -> OpaquePointer {
    var statement: OpaquePointer?
    let result = sql.withCString { sqlite3_prepare_v2(db, $0, -1, &statement, nil) }
    guard result == SQLITE_OK, let statement else {
      if let statement { sqlite3_finalize(statement) }
      throw NSError(
        domain: "AGYTests",
        code: Int(result),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]
      )
    }
    return statement
  }

  private func bindData(_ data: Data?, to statement: OpaquePointer, index: Int32, db: OpaquePointer)
    throws
  {
    guard let data else {
      sqlite3_bind_null(statement, index)
      return
    }
    if data.isEmpty {
      sqlite3_bind_zeroblob(statement, index, 0)
      return
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let result = data.withUnsafeBytes { raw in
      sqlite3_bind_blob(statement, index, raw.baseAddress, Int32(raw.count), transient)
    }
    guard result == SQLITE_OK else {
      throw NSError(
        domain: "AGYTests",
        code: Int(result),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]
      )
    }
  }

  private func stepDone(_ statement: OpaquePointer, db: OpaquePointer) throws {
    let result = sqlite3_step(statement)
    guard result == SQLITE_DONE else {
      throw NSError(
        domain: "AGYTests",
        code: Int(result),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]
      )
    }
  }
}

private enum AGYTestError: Error {
  case closed
}

private enum AGYTestProto {
  static func varint(_ value: UInt64) -> Data {
    var result = Data()
    var remaining = value
    repeat {
      var byte = UInt8(remaining & 0x7F)
      remaining >>= 7
      if remaining != 0 {
        byte |= 0x80
      }
      result.append(byte)
    } while remaining != 0
    return result
  }

  static func key(_ field: Int, _ wire: UInt64) -> Data {
    varint((UInt64(field) << 3) | wire)
  }

  static func varintField(_ field: Int, _ value: UInt64) -> Data {
    key(field, 0) + varint(value)
  }

  static func bytesField(_ field: Int, _ data: Data) -> Data {
    key(field, 2) + varint(UInt64(data.count)) + data
  }

  static func stringField(_ field: Int, _ value: String) -> Data {
    bytesField(field, Data(value.utf8))
  }

  static func fixed32Field(_ field: Int) -> Data {
    key(field, 5) + Data([1, 2, 3, 4])
  }

  static func fixed64Field(_ field: Int) -> Data {
    key(field, 1) + Data([1, 2, 3, 4, 5, 6, 7, 8])
  }

  static func timestamp(seconds: Int64, nanos: Int64 = 0) -> Data {
    var data = varintField(1, UInt64(bitPattern: seconds))
    if nanos != 0 {
      data += varintField(2, UInt64(bitPattern: nanos))
    }
    return data
  }

  static func stepMetadata(
    seconds: Int64,
    nanos: Int64 = 0,
    generationIndex: Int64,
    includeGenerationIndexField: Bool = true,
    sourceSession: String,
    unknown: Data = Data()
  ) -> Data {
    var reference = Data()
    if includeGenerationIndexField {
      reference += varintField(3, UInt64(bitPattern: generationIndex))
    }
    if !sourceSession.isEmpty {
      reference += stringField(4, sourceSession)
    }
    return bytesField(1, timestamp(seconds: seconds, nanos: nanos))
      + bytesField(20, reference)
      + unknown
  }

  static func duration(seconds: Int64, nanos: Int64 = 0) -> Data {
    var data = varintField(1, UInt64(bitPattern: seconds))
    if nanos != 0 {
      data += varintField(2, UInt64(bitPattern: nanos))
    }
    return data
  }

  static func usage(
    modelCode: UInt64 = 1532,
    uncached: UInt64,
    output: UInt64,
    cacheWrite: UInt64?,
    cacheRead: UInt64?,
    extra: Data = Data()
  ) -> Data {
    var data = varintField(1, modelCode)
    if uncached != 0 {
      data += varintField(2, uncached)
    }
    if output != 0 {
      data += varintField(3, output)
    }
    if let cacheWrite {
      data += varintField(4, cacheWrite)
    }
    if let cacheRead {
      data += varintField(5, cacheRead)
    }
    return data + extra
  }

  static func generation(
    usage: Data,
    first: Data?,
    streaming: Data?,
    modelName: String?,
    modelID: String?,
    extra: Data = Data(),
    topExtra: Data = Data()
  ) -> Data {
    var data = bytesField(4, usage)
    if let first {
      data += bytesField(11, first)
    }
    if let streaming {
      data += bytesField(12, streaming)
    }
    if let modelName {
      data += stringField(19, modelName)
    }
    if let modelID {
      data += stringField(21, modelID)
    }
    data += extra
    return topExtra + bytesField(1, data)
  }
}
