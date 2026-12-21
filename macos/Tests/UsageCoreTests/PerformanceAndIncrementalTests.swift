import Foundation
import SQLite3
import Testing
@testable import UsageCore

private func temporaryRoot() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

private func sql(_ url: URL, _ statement: String) throws {
  var db: OpaquePointer?
  defer { sqlite3_close(db) }
  guard sqlite3_open(url.path, &db) == SQLITE_OK,
    sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK
  else { throw StoreError.database }
}

private let firstLine = #"{"timestamp":1700000000,"model":"alpha"}"# + "\n"

@Test func incrementalOpenCodexWaitsForNewlineAndResets() throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("usage.jsonl")
  try Data((firstLine + #"{"timestamp":"#).utf8).write(to: file)
  let first = try History.readOpenCodexIncremental(url: file, cursor: nil)
  #expect(first.events.map(\.model) == ["alpha"])
  #expect(first.cursor.offset == UInt64(firstLine.utf8.count))
  let idle = try History.readOpenCodexIncremental(url: file, cursor: first.cursor)
  #expect(idle.events.isEmpty && idle.cursor == first.cursor)
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  try handle.seekToEnd()
  let end = #"1700000001,"model":"beta","padding":""# + String(repeating: "x", count: 70000) + "\"}\n"
  try handle.write(contentsOf: Data((end + firstLine).utf8))
  let second = try History.readOpenCodexIncremental(url: file, cursor: idle.cursor)
  #expect(second.events.map(\.model) == ["beta", "alpha"])
  let full = try History.read(oc: file, cc: nil)
  #expect(Set((first.events + second.events).map(\.id)) == Set(full.map(\.id)))
  try handle.truncate(atOffset: 0)
  try handle.seek(toOffset: 0)
  try handle.write(contentsOf: Data(firstLine.utf8))
  let reset = try History.readOpenCodexIncremental(url: file, cursor: second.cursor)
  #expect(reset.events == first.events)
  try handle.seek(toOffset: 0)
  try handle.write(contentsOf: Data(firstLine.replacingOccurrences(of: "alpha", with: "gamma").utf8))
  let rewritten = try History.readOpenCodexIncremental(url: file, cursor: reset.cursor)
  #expect(rewritten.events.map(\.model) == ["gamma"])
}

@Test func incrementalCCSwitchUsesTableBoundsAndInode() throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("cc.db")
  let schema = """
    CREATE TABLE proxy_request_logs(app_type,created_at,model,request_model,input_tokens,
      output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,latency_ms,
      first_token_ms,status_code,session_id);
    INSERT INTO proxy_request_logs(app_type,created_at,model) VALUES('agy',10,'a');
    """
  try sql(file, schema)
  let first = try History.readCCSwitchIncremental(url: file, cursor: nil)
  #expect(first.events.map(\.model) == ["a"])
  try sql(file, "INSERT INTO proxy_request_logs(app_type,created_at,model) VALUES('agy',5,'b'),('other',20,'c')")
  let second = try History.readCCSwitchIncremental(url: file, cursor: first.cursor)
  #expect(second.events.map(\.model) == ["b"])
  #expect(second.cursor.lastRowID == 3)
  let idle = try History.readCCSwitchIncremental(url: file, cursor: second.cursor)
  #expect(idle.events.isEmpty && idle.cursor == second.cursor)
  try sql(file, "DELETE FROM proxy_request_logs WHERE rowid=1")
  let reset = try History.readCCSwitchIncremental(url: file, cursor: idle.cursor)
  #expect(reset.events == second.events)
  try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("old.db"))
  try sql(file, schema.replacingOccurrences(of: "'a'", with: "'new'"))
  let replaced = try History.readCCSwitchIncremental(url: file, cursor: first.cursor)
  #expect(replaced.events.map(\.model) == ["new"])
}

@Test func unchangedHistoryAndCursorsDoNotWrite() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  let file = root.appendingPathComponent("usage.jsonl")
  try Data(firstLine.utf8).write(to: file)
  let batch = try History.readOpenCodexIncremental(url: file, cursor: nil)
  _ = try await store.history(batch.events, commit: true, cursor: .openCodex(batch.cursor))
  let now = Date()
  let quota = Quota("test", "test", "", [Bucket("5h", 50, nil)], time: now)
  _ = try await store.observe(quota, now: now)
  try sql(root.appendingPathComponent("usage.sqlite"), """
    CREATE TRIGGER forbid_write BEFORE INSERT ON records
    BEGIN SELECT RAISE(ABORT,'unexpected write'); END;
    """)
  let reopened = try Store(directory: root)
  #expect(try await reopened.openCodexCursor() == batch.cursor)
  _ = try await reopened.history([], commit: true, cursor: .openCodex(batch.cursor))
  _ = try await reopened.observe(quota, now: now.addingTimeInterval(1))
  #expect(try await reopened.samples().count == 1)
}

@Test func usedModelsAndSmallPrunePreserveRecentRows() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  let now = Date()
  func event(_ id: String, _ model: String, age: Double = 0) -> Event {
    Event(id: id, time: now.addingTimeInterval(-age), provider: "Codex", model: model,
      session: "", input: 1, output: 1, source: "oc")
  }
  #expect(try await store.usedModels().isEmpty)
  let rows = [event("1", "z"), event("2", "a"), event("3", "a"), event("4", "b", age: 90000)]
  _ = try await store.history(rows, commit: true)
  #expect(try await store.usedModels() == ["a", "b", "z"])
  #expect(try await store.pruneEvents(olderThanDays: 1, now: now) == 1)
  #expect(try await store.usedModels() == ["a", "z"])
  let kept = try await store.events(from: .distantPast, to: .distantFuture)
  #expect(Set(kept.map(\.id)) == ["1", "2", "3"])
}

@Test func supplementPagesResumeAtCommittedBoundaries() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  let oc = root.appendingPathComponent("usage.jsonl")
  try Data(String(repeating: firstLine, count: 5).utf8).write(to: oc)
  let cc = root.appendingPathComponent("cc.db")
  try sql(cc, """
    CREATE TABLE proxy_request_logs(app_type,created_at,model,request_model,input_tokens,
      output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,latency_ms,
      first_token_ms,status_code,session_id);
    INSERT INTO proxy_request_logs(app_type,created_at,model)
      VALUES('agy',1,'m'),('other',2,'m'),('agy',3,'m'),('agy',4,'m');
    """)
  for index in 0..<3 {
    let page = try await History.readOpenCodexPage(url: oc, cursor: store.openCodexCursor(), limit: 2)
    #expect(page.hasMore == (index < 2))
    #expect(page.events.count == (index == 2 ? 1 : 2))
    _ = try await store.history(page.events, commit: true, cursor: .openCodex(page.cursor))
    let other = try await History.readCCSwitchPage(url: cc, cursor: store.ccSwitchCursor(), limit: 1)
    #expect(other.hasMore == (index < 2))
    #expect(other.events.count == 1)
    _ = try await store.history(other.events, commit: true, cursor: .ccSwitch(other.cursor))
  }
  let full = try History.read(oc: oc, cc: cc)
  let rows = try await store.events(from: .distantPast, to: .distantFuture)
  #expect(Set(rows.map(\.id)) == Set(full.map(\.id)))
}

@Test func pagedCollisionsBeyond32IdentitiesMatchFullRead() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)

  // OpenCodex: repeated identical event separated by 45 distinct events across pages.
  let oc = root.appendingPathComponent("usage.jsonl")
  var ocLines = [firstLine]
  for i in 1...45 {
    ocLines.append(#"{"timestamp":\#(1700000000 + i),"model":"m-\#(i)"}"# + "\n")
  }
  ocLines.append(firstLine)
  try Data(ocLines.joined().utf8).write(to: oc)

  // CC Switch: include an invalid created_at row sharing request_id, plus reverse-ordered
  // differing content under the same request_id separated by 45 distinct rows across pages.
  let cc = root.appendingPathComponent("cc.db")
  var ccInserts = [
    """
    CREATE TABLE proxy_request_logs(app_type,created_at,model,request_model,input_tokens,
      output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,latency_ms,
      first_token_ms,status_code,session_id,request_id);
    INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',NULL,'skip-null','req-same');
    INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy','not-a-num','skip-bad','req-same');
    INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',100,'dup-content',NULL);
    INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',101,'z-first','req-same');
    """
  ]
  for i in 1...45 {
    ccInserts.append(
      "INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',\(1000 + i),'u-\(i)','req-\(i)');"
    )
  }
  ccInserts.append(
    "INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',100,'dup-content',NULL);"
  )
  ccInserts.append(
    "INSERT INTO proxy_request_logs(app_type,created_at,model,request_id) VALUES('agy',101,'a-second','req-same');"
  )
  try sql(cc, ccInserts.joined(separator: "\n"))

  var ocPages = 0
  while true {
    let page = try await History.readOpenCodexPage(url: oc, cursor: store.openCodexCursor(), limit: 15)
    ocPages += 1
    _ = try await store.history(page.events, commit: true, cursor: .openCodex(page.cursor))
    if !page.hasMore { break }
  }
  #expect(ocPages >= 4)

  var ccPages = 0
  while true {
    let page = try await History.readCCSwitchPage(url: cc, cursor: store.ccSwitchCursor(), limit: 15)
    ccPages += 1
    _ = try await store.history(page.events, commit: true, cursor: .ccSwitch(page.cursor))
    if !page.hasMore { break }
  }
  #expect(ccPages >= 4)

  let full = try History.read(oc: oc, cc: cc)
  let stored = try await store.events(from: .distantPast, to: .distantFuture)
  let storedSorted = stored.sorted { lhs, rhs in
    if lhs.time != rhs.time { return lhs.time < rhs.time }
    return lhs.id < rhs.id
  }
  #expect(stored.count == 47 + 49)
  // Verify exact Event-for-Event equality (not just ID sets) so colliding events keep identical IDs.
  #expect(storedSorted == full)
}

@Test func openCodexInPlaceRewriteAnywhereBeforeCursorResetsCursor() throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("usage.jsonl")

  // Build a >20 KB file and rewrite a line strictly between prefix (0..4096) and midpoint/tail windows.
  let prefixBlock =
    #"{"timestamp":1700000000,"model":"prefix","padding":""#
    + String(repeating: "p", count: 4200) + "\"}\n"
  let betweenOld = #"{"timestamp":1700000001,"model":"mid-old"}"# + "\n"
  let betweenNew = #"{"timestamp":1700000001,"model":"mid-new"}"# + "\n"
  #expect(betweenOld.utf8.count == betweenNew.utf8.count)
  let fillerBlock =
    #"{"timestamp":1700000002,"model":"filler","padding":""#
    + String(repeating: "f", count: 16000) + "\"}\n"

  try Data((prefixBlock + betweenOld + fillerBlock).utf8).write(to: file)
  let first = try History.readOpenCodexIncremental(url: file, cursor: nil)
  #expect(first.events.map(\.model) == ["prefix", "mid-old", "filler"])

  // Overwrite only the interior line in-place (same inode, same length, identical prefix/mid/tail).
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  try handle.seek(toOffset: UInt64(prefixBlock.utf8.count))
  try handle.write(contentsOf: Data(betweenNew.utf8))

  let afterRewrite = try History.readOpenCodexIncremental(url: file, cursor: first.cursor)
  #expect(afterRewrite.events.map(\.model) == ["prefix", "mid-new", "filler"])
}

@Test func ccSwitchRebuiltWithIdenticalBoundsAndReplacedMiddleResetsCursor() throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("cc.db")
  try sql(file, """
    CREATE TABLE proxy_request_logs(app_type,created_at,model,request_model,input_tokens,
      output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,latency_ms,
      first_token_ms,status_code,session_id);
    INSERT INTO proxy_request_logs(rowid,app_type,created_at,model)
      VALUES(1,'agy',10,'first-keep'),(2,'agy',20,'middle-old'),(3,'agy',30,'last-keep');
    """)

  let first = try History.readCCSwitchIncremental(url: file, cursor: nil)
  #expect(first.events.map(\.model) == ["first-keep", "middle-old", "last-keep"])
  #expect(first.cursor.minRowID == 1 && first.cursor.lastRowID == 3)

  // Clear and rebuild reusing rowid 1..3 with identical first and last rows, replacing only middle row 2.
  try sql(file, """
    DELETE FROM proxy_request_logs;
    INSERT INTO proxy_request_logs(rowid,app_type,created_at,model)
      VALUES(1,'agy',10,'first-keep'),(2,'agy',20,'middle-new'),(3,'agy',30,'last-keep');
    """)

  let rebuilt = try History.readCCSwitchIncremental(url: file, cursor: first.cursor)
  #expect(rebuilt.events.map(\.model) == ["first-keep", "middle-new", "last-keep"])
}

@Test func sessionAttributionResolutionRejectsInvalidInputWithoutEcho() {
  #expect(LocalConfig.resolveSessionAttribution("  主号  ") == .assigned("主号"))
  #expect(LocalConfig.resolveSessionAttribution("   ") == .cleared)
  #expect(LocalConfig.resolveSessionAttribution("user@example.com") == .rejected)
  #expect(LocalConfig.resolveSessionAttribution("Bearer secret-token") == .rejected)
  #expect(LocalConfig.resolveSessionAttribution("sk-live-123456") == .rejected)
  #expect(LocalConfig.resolveSessionAttribution("bad\nline") == .rejected)
  #expect(LocalConfig.resolveSessionAttribution(String(repeating: "a", count: 65)) == .rejected)
}

@Test func sqliteV1MigrationBackfillsStructuredColumnsAndStreamingQueriesMatch() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let dbURL = root.appendingPathComponent("usage.sqlite")

  // Build an authentic v1 database (5 columns, BLOB JSON values, links table, user_version = 1).
  let now = Date(timeIntervalSince1970: 1_750_000_000)
  let nativeAgy = Event(
    id: "n-agy-1", time: now, provider: "Antigravity", model: "gemini-3-pro",
    session: "sess-a", input: 1_000, cached: 800, output: 120, write: 20, reasoning: 10,
    account: nil, duration: nil, first: nil, status: nil, source: "native",
    cost: nil, currency: nil)
  let importedAgy = Event(
    id: "cc-agy-1", time: now, provider: "Antigravity", model: "gemini-3-pro",
    session: "sess-a", input: 1_000, cached: 800, output: 120, write: 20, reasoning: nil,
    account: nil, duration: 2400, first: 300, status: 200, source: "cc",
    cost: 0.012, currency: "USD")
  let codexEvent = Event(
    id: "n-codex-1", time: now.addingTimeInterval(60), provider: "Codex", model: "gpt-5.4-mini",
    session: "sess-c", input: 2_000, cached: 1_000, output: 200, write: 0, reasoning: nil,
    account: nil, duration: 1_500, first: 200, status: 200, source: "native",
    cost: nil, currency: nil)

  var dbHandle: OpaquePointer?
  guard sqlite3_open(dbURL.path, &dbHandle) == SQLITE_OK, let rawDB = dbHandle else {
    throw StoreError.database
  }
  defer { if let dbHandle { sqlite3_close(dbHandle) } }
  let createV1 = """
    CREATE TABLE events(id TEXT PRIMARY KEY, time REAL, source TEXT, signature TEXT, value BLOB);
    CREATE TABLE records(key TEXT PRIMARY KEY, value BLOB);
    CREATE TABLE links(native TEXT PRIMARY KEY, imported TEXT UNIQUE);
    PRAGMA user_version = 1;
    """
  #expect(sqlite3_exec(rawDB, createV1, nil, nil, nil) == SQLITE_OK)
  let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  for e in [nativeAgy, importedAgy, codexEvent] {
    var stmt: OpaquePointer?
    #expect(
      sqlite3_prepare_v2(rawDB, "INSERT INTO events VALUES(?,?,?,?,?)", -1, &stmt, nil) == SQLITE_OK
    )
    defer { sqlite3_finalize(stmt) }
    let blob = try JSONEncoder().encode(e)
    sqlite3_bind_text(stmt, 1, e.id, -1, transient)
    sqlite3_bind_double(stmt, 2, e.time.timeIntervalSince1970)
    sqlite3_bind_text(stmt, 3, e.source, -1, transient)
    sqlite3_bind_text(stmt, 4, "sig", -1, transient)
    _ = blob.withUnsafeBytes {
      sqlite3_bind_blob(stmt, 5, $0.baseAddress, Int32($0.count), transient)
    }
    #expect(sqlite3_step(stmt) == SQLITE_DONE)
  }
  #expect(
    sqlite3_exec(rawDB, "INSERT INTO links VALUES('n-agy-1','cc-agy-1')", nil, nil, nil)
      == SQLITE_OK)
  sqlite3_close(rawDB)
  dbHandle = nil

  // Open via Store: triggers automatic v1 -> v2 migration without touching data.
  let store = try Store(directory: root)
  let bindings = ["Antigravity|sess-a": "主号"]
  let prices = DefaultPrices.builtin

  let opts = try await store.filterOptions(
    from: .distantPast, to: .distantFuture, bindings: bindings, hints: [:])
  #expect(opts.accounts == ["主号"])
  #expect(opts.models == ["gemini-3-pro", "gpt-5.4-mini"])
  #expect(try await store.usedModels() == ["gemini-3-pro", "gpt-5.4-mini"])

  // Streaming analytics must match in-memory AnalyticsSnapshot.compute bit-for-bit.
  let streamed = try await store.analytics(
    from: .distantPast, to: .distantFuture, range: .day7,
    bindings: bindings, hints: [:], prices: prices)
  let rawEvents = try await store.events(from: .distantPast, to: .distantFuture).map { e -> Event in
    var copy = e
    if let b = bindings[e.provider + "|" + e.session] { copy.account = b }
    return copy
  }
  let inMemory = AnalyticsSnapshot.compute(events: rawEvents, range: .day7, prices: prices)
  #expect(streamed == inMemory)

  // Filtered by provider & account + SQLite pagination & sorting.
  let agyOnly = try await store.analytics(
    from: .distantPast, to: .distantFuture, range: .day7,
    provider: "Antigravity", account: "主号", bindings: bindings, hints: [:], prices: prices)
  #expect(agyOnly.summary.count == 1)
  #expect(agyOnly.summary.input == 1_000)
  #expect(agyOnly.perf.first?.durationP50 == 2400)

  let byDurDesc = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, sortKey: .duration, ascending: false,
    page: 0, pageSize: 10, bindings: bindings, hints: [:])
  #expect(byDurDesc.totalCount == 2)
  #expect(byDurDesc.items.map(\.id) == ["n-agy-1", "n-codex-1"])
  #expect(byDurDesc.items.first?.source == "native+cc")
  #expect(byDurDesc.items.first?.account == "主号")

  let byHitAsc = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, sortKey: .hitRate, ascending: true,
    page: 0, pageSize: 10, bindings: bindings, hints: [:])
  #expect(byHitAsc.items.map(\.id) == ["n-codex-1", "n-agy-1"])

  let agyPage = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, provider: "Antigravity", account: "主号",
    sortKey: .time, ascending: false, page: 0, pageSize: 10, bindings: bindings, hints: [:])
  #expect(agyPage.totalCount == 1 && agyPage.items.map(\.id) == ["n-agy-1"])
}

@Test func priceIndexAndStreamingAnalyticsScaleFastWithManyPrices() throws {
  let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
  var prices = DefaultPrices.builtin
  for i in 0..<240 {
    prices.append(
      Price(model: "vendor-model-\(i)", input: 1.0, read: 0.1, output: 2.0, isBuiltin: false))
  }
  prices.append(
    Price(
      model: "gpt-5.4", input: 5.0, read: 0.5, output: 20.0,
      date: baseTime.addingTimeInterval(3600)))

  var events = [Event]()
  events.reserveCapacity(10_000)
  let models = ["gpt-5.4", "gpt-5.4-mini", "claude-sonnet-4-6-20260101", "deepseek-chat", "unknown-x"]
  for i in 0..<10_000 {
    events.append(
      Event(
        id: "e-\(i)", time: baseTime.addingTimeInterval(Double(i)),
        provider: i % 3 == 0 ? "Codex" : (i % 3 == 1 ? "DeepSeek" : "Antigravity"),
        model: models[i % models.count], session: "s-\(i % 20)",
        input: 1_000, cached: 800, output: 100, duration: 500 + (i % 1000), first: 100))
  }

  let start = ContinuousClock.now
  let snap = AnalyticsSnapshot.compute(events: events, range: .day7, prices: prices)
  let elapsed = ContinuousClock.now - start

  #expect(snap.summary.count == 10_000)
  #expect(snap.summary.unpriced == 2_000)
  #expect(snap.models.count == 15)
  // Effective date override: later gpt-5.4 events use 5.0/0.5/20.0, earlier ones use builtin 2.5/0.25/15.0.
  #expect((snap.summary.costs["USD"] ?? 0) > 0)
  #expect(elapsed < .seconds(1))
}

@Test func batchObservationsMatchSequentialHistoryAndWriteOnce() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  let reference = try Store(directory: root.appendingPathComponent("reference"))
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  let rows = (0..<8).map { i in
    Quota("q", "q", "", [Bucket("5h", Double(90 - i), nil)],
      time: now.addingTimeInterval(Double(i - 8) * 300), accountId: String(i % 2))
  }
  var expected = [Quota]()
  for row in rows { expected.append(try await reference.observe(row, now: now)) }
  try sql(root.appendingPathComponent("usage.sqlite"), """
    CREATE TRIGGER one_write BEFORE INSERT ON records WHEN EXISTS(
      SELECT 1 FROM records WHERE key='quota_history')
    BEGIN SELECT RAISE(ABORT,'duplicate history write'); END;
    """)
  let observed = try await store.observeBatch(rows, now: now)
  #expect(observed == expected)
  let history = try await reference.samples()
  #expect(try await store.samples() == history)
  _ = try await store.observeBatch(rows, now: now)
}

@Test func filteredPageCountsFollowMappingAndDatabaseChanges() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try Store(directory: root)
  func row(_ i: Int) -> Event {
    Event(id: String(i), time: Date(timeIntervalSince1970: Double(i)), provider: "Codex",
      model: "m", session: "s", input: i, output: 1, source: "oc")
  }
  let mapping = ["Codex|s": "me"]
  _ = try await store.history((1...5).map(row), commit: true)
  let snap = try await store.analytics(from: .distantPast, to: .distantFuture, range: .all,
    account: "me", bindings: mapping)
  #expect(snap.summary.count == 5)
  func page(_ index: Int, _ labels: [String: String]) async throws -> RequestsPage {
    try await store.requestsPage(from: .distantPast, to: .distantFuture, account: "me",
      page: index, pageSize: 2, bindings: labels)
  }
  #expect(try await page(1, mapping).items.map(\.id) == ["3", "2"])
  #expect(try await page(99, mapping).items.map(\.id) == ["1"])
  #expect(try await page(0, [:]).totalCount == 0)
  #expect(try await page(0, mapping).totalCount == 5)
  _ = try await store.history([row(6)], commit: true)
  #expect(try await page(0, mapping).totalCount == 6)
  try sql(root.appendingPathComponent("usage.sqlite"), "DELETE FROM events WHERE id='6'")
  #expect(try await page(0, mapping).totalCount == 5)
}

@Test func scanStampCacheFollowsExternalCursorDeletionAndFileRemoval() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appendingPathComponent(".codex/sessions")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let file = folder.appendingPathComponent("session.jsonl")
  try Data("{}\n".utf8).write(to: file)
  let store = try Store(directory: root)
  _ = try await store.scan(home: root)
  let keys = try await store.cursorKeys()
  #expect(keys.count == 1)
  try sql(root.appendingPathComponent("usage.sqlite"), "DELETE FROM records WHERE key GLOB 'cursor:*'")
  _ = try await store.scan(home: root)
  #expect(try await store.cursorKeys() == keys)
  let moved = root.appendingPathComponent("held.jsonl")
  try FileManager.default.moveItem(at: file, to: moved)
  _ = try await store.scan(home: root)
  #expect(try await store.cursorKeys().isEmpty)
  try FileManager.default.moveItem(at: moved, to: file)
  _ = try await store.scan(home: root)
  #expect(try await store.cursorKeys() == keys)
}
