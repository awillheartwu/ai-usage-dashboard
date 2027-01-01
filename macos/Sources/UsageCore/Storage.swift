import CryptoKit
import Foundation
import SQLite3

public enum StoreError: Error, LocalizedError {
  case database, unexpectedSchema, invalidBackupDestination, backupFailed
  public var errorDescription: String? {
    switch self {
    case .database: return "本地统计库读写失败"
    case .unexpectedSchema: return "本地数据库版本不兼容"
    case .invalidBackupDestination: return "不能覆盖当前正在使用的本地统计库文件"
    case .backupFailed: return "在线数据库备份失败，已保留原文件"
    }
  }
}

public struct PruneCompactionError: Error {
  public let deletedCount: Int
}

public struct ImportReport: Sendable {
  public var incoming = 0, duplicates = 0, conflicts = 0, inserted = 0, missing = 0, linked = 0
  public var summary: String {
    "读取 \(incoming) · 新增 \(inserted) · 重复 \(duplicates) · 补充 \(linked) · 冲突 \(conflicts) · 无计量 \(missing)"
  }
}
extension Event {
  var signature: String {
    [
      provider,
      provider == "Antigravity"
        ? session : (model.lowercased().split(separator: "/").last.map(String.init) ?? model),
      String(input), String(cached ?? -1), String(output),
    ].joined(separator: "|")
  }
  public var tps: Double? {
    guard let duration, let first, duration > first else { return nil }
    return Double(output) * 1000 / Double(duration - first)
  }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private final class Database {
  let handle: OpaquePointer
  init(_ path: String) throws {
    var p: OpaquePointer?
    guard sqlite3_open(path, &p) == SQLITE_OK, let p else {
      sqlite3_close(p)
      throw StoreError.database
    }
    handle = p
    sqlite3_busy_timeout(p, 2000)
    try exec(
      "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-1500; PRAGMA wal_autocheckpoint=200; PRAGMA journal_size_limit=4194304; PRAGMA temp_store=MEMORY;"
    )
    var version = 0
    try query("PRAGMA user_version") { version = Int(sqlite3_column_int($0, 0)) }
    guard version <= 3 else { throw StoreError.unexpectedSchema }
    try exec(
      """
      CREATE TABLE IF NOT EXISTS events(
        id TEXT PRIMARY KEY,
        time REAL,
        source TEXT,
        signature TEXT,
        value BLOB,
        provider TEXT,
        model TEXT,
        session TEXT,
        input INTEGER,
        cached INTEGER,
        output INTEGER,
        write_tokens INTEGER,
        reasoning INTEGER,
        account TEXT,
        duration INTEGER,
        first_ms INTEGER,
        status INTEGER,
        cost REAL,
        currency TEXT,
        host TEXT
      );
      CREATE INDEX IF NOT EXISTS chronological ON events(time,id);
      CREATE INDEX IF NOT EXISTS matching ON events(signature,time);
      CREATE TABLE IF NOT EXISTS records(key TEXT PRIMARY KEY, value BLOB);
      CREATE TABLE IF NOT EXISTS links(native TEXT PRIMARY KEY, imported TEXT UNIQUE);
      """)
    if version < 2 {
      try migrateToV2()
    }
    if version < 3 {
      try migrateToV3()
    } else {
      try exec(
        """
        CREATE INDEX IF NOT EXISTS events_provider_time ON events(provider, time DESC, id DESC);
        CREATE INDEX IF NOT EXISTS events_model ON events(model);
        CREATE INDEX IF NOT EXISTS events_host_time ON events(host, time DESC, id DESC);
        """)
    }
  }
  private func migrateToV2() throws {
    try transaction {
      var existing = Set<String>()
      try query("PRAGMA table_info(events)") { ptr in
        if let name = sqlite3_column_text(ptr, 1) {
          existing.insert(String(cString: name))
        }
      }
      let additions: [(String, String)] = [
        ("provider", "TEXT"),
        ("model", "TEXT"),
        ("session", "TEXT"),
        ("input", "INTEGER"),
        ("cached", "INTEGER"),
        ("output", "INTEGER"),
        ("write_tokens", "INTEGER"),
        ("reasoning", "INTEGER"),
        ("account", "TEXT"),
        ("duration", "INTEGER"),
        ("first_ms", "INTEGER"),
        ("status", "INTEGER"),
        ("cost", "REAL"),
        ("currency", "TEXT"),
      ]
      for (col, kind) in additions where !existing.contains(col) {
        try exec("ALTER TABLE events ADD COLUMN \(col) \(kind)")
      }
      // Backfill v1 rows entirely inside SQLite C engine (CAST BLOB -> TEXT avoids JSONB error).
      try exec(
        """
        UPDATE events SET
          provider = COALESCE(json_extract(CAST(value AS TEXT), '$.provider'), ''),
          model = COALESCE(json_extract(CAST(value AS TEXT), '$.model'), ''),
          session = COALESCE(json_extract(CAST(value AS TEXT), '$.session'), ''),
          input = COALESCE(json_extract(CAST(value AS TEXT), '$.input'), 0),
          cached = json_extract(CAST(value AS TEXT), '$.cached'),
          output = COALESCE(json_extract(CAST(value AS TEXT), '$.output'), 0),
          write_tokens = json_extract(CAST(value AS TEXT), '$.write'),
          reasoning = json_extract(CAST(value AS TEXT), '$.reasoning'),
          account = json_extract(CAST(value AS TEXT), '$.account'),
          duration = json_extract(CAST(value AS TEXT), '$.duration'),
          first_ms = json_extract(CAST(value AS TEXT), '$.first'),
          status = json_extract(CAST(value AS TEXT), '$.status'),
          cost = json_extract(CAST(value AS TEXT), '$.cost'),
          currency = json_extract(CAST(value AS TEXT), '$.currency')
        WHERE provider IS NULL;
        CREATE INDEX IF NOT EXISTS events_provider_time ON events(provider, time DESC, id DESC);
        CREATE INDEX IF NOT EXISTS events_model ON events(model);
        PRAGMA user_version=2;
        """)
    }
    sqlite3_db_release_memory(handle)
  }
  private func migrateToV3() throws {
    try transaction {
      var existing = Set<String>()
      try query("PRAGMA table_info(events)") { ptr in
        if let name = sqlite3_column_text(ptr, 1) {
          existing.insert(String(cString: name))
        }
      }
      if !existing.contains("host") {
        try exec("ALTER TABLE events ADD COLUMN host TEXT")
      }
      try exec(
        """
        UPDATE events SET
          host = json_extract(CAST(value AS TEXT), '$.host')
        WHERE host IS NULL AND json_extract(CAST(value AS TEXT), '$.host') IS NOT NULL;
        CREATE INDEX IF NOT EXISTS events_provider_time ON events(provider, time DESC, id DESC);
        CREATE INDEX IF NOT EXISTS events_model ON events(model);
        CREATE INDEX IF NOT EXISTS events_host_time ON events(host, time DESC, id DESC);
        PRAGMA user_version=3;
        """)
    }
    sqlite3_db_release_memory(handle)
  }
  deinit { sqlite3_close(handle) }
  func exec(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.database }
  }
  func query(_ sql: String, _ args: [Any] = [], _ row: (OpaquePointer) throws -> Void = { _ in })
    throws
  {
    var ptr: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &ptr, nil) == SQLITE_OK, let ptr else {
      throw StoreError.database
    }
    defer { sqlite3_finalize(ptr) }
    for (n, arg) in args.enumerated() {
      let i = Int32(n + 1)
      let rc: Int32
      switch arg {
      case is NSNull:
        rc = sqlite3_bind_null(ptr, i)
      case let x as Data:
        rc = x.withUnsafeBytes {
          sqlite3_bind_blob(ptr, i, $0.baseAddress, Int32($0.count), transient)
        }
      case let x as Double: rc = sqlite3_bind_double(ptr, i, x)
      case let x as Int: rc = sqlite3_bind_int64(ptr, i, Int64(x))
      case let x as Int64: rc = sqlite3_bind_int64(ptr, i, x)
      case let x as String: rc = sqlite3_bind_text(ptr, i, x, -1, transient)
      default: throw StoreError.database
      }
      guard rc == SQLITE_OK else { throw StoreError.database }
    }
    while true {
      switch sqlite3_step(ptr) {
      case SQLITE_ROW: try row(ptr)
      case SQLITE_DONE: return
      default: throw StoreError.database
      }
    }
  }
  func decoded<T: Decodable>(_ p: OpaquePointer, column: Int32 = 0) throws -> T {
    guard let b = sqlite3_column_blob(p, column) else { throw StoreError.database }
    return try JSONDecoder().decode(
      T.self, from: Data(bytes: b, count: Int(sqlite3_column_bytes(p, column))))
  }
  func get<T: Decodable>(_ key: String) throws -> T? {
    var result: T?
    try query("SELECT value FROM records WHERE key=?", [key]) { result = try decoded($0) }
    return result
  }
  func put<T: Encodable>(_ key: String, _ value: T) throws {
    try query(
      "INSERT OR REPLACE INTO records VALUES (?,?)", [key, try JSONEncoder().encode(value)])
  }
  func transaction<T>(_ action: () throws -> T) throws -> T {
    try exec("BEGIN IMMEDIATE")
    do {
      let result = try action()
      try exec("COMMIT")
      return result
    } catch {
      try? exec("ROLLBACK")
      throw error
    }
  }
  func link(native: String, imported: String) throws {
    try query("INSERT INTO links(native,imported) VALUES(?,?)", [native, imported])
  }
  func write(_ e: Event) throws {
    try query(
      """
      INSERT OR REPLACE INTO events(
        id, time, source, signature, value,
        provider, model, session, input, cached, output,
        write_tokens, reasoning, account, duration, first_ms, status, cost, currency, host
      ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        e.id, e.time.timeIntervalSince1970, e.source, e.signature, try JSONEncoder().encode(e),
        e.provider, e.model, e.session, e.input, e.cached ?? NSNull(), e.output,
        e.write ?? NSNull(), e.reasoning ?? NSNull(), e.account ?? NSNull(),
        e.duration ?? NSNull(), e.first ?? NSNull(), e.status ?? NSNull(),
        e.cost ?? NSNull(), e.currency ?? NSNull(), e.host ?? NSNull(),
      ])
  }
  func releaseMemory() {
    sqlite3_db_release_memory(handle)
  }
}

struct FileState: Codable {
  var stamp: String
  var cursor: Cursor
}
public struct Scan: Sendable {
  public var counts: [String: Int] = [:]
  public var errors: [String: Int] = [:]
  public var changes = 0
  public init() {}
}
public enum SupplementCursor: Equatable, Sendable {
  case openCodex(OpenCodexCursor)
  case ccSwitch(CCSwitchCursor)
}

public actor Store {
  private var modelCache: [String]?

  public func usedModels() throws -> [String] {
    if let modelCache { return modelCache }
    var models = Set<String>()
    try db.query("SELECT DISTINCT model FROM events WHERE model IS NOT NULL AND model != ''") {
      if let text = sqlite3_column_text($0, 0) {
        models.insert(String(cString: text))
      }
    }
    let sorted = models.sorted()
    modelCache = sorted
    return sorted
  }

  public func releaseMemory() {
    db.releaseMemory()
    try? db.exec("PRAGMA shrink_memory;")
  }

  private static func colText(_ p: OpaquePointer, _ i: Int32) -> String? {
    guard sqlite3_column_type(p, i) != SQLITE_NULL, let ptr = sqlite3_column_text(p, i) else {
      return nil
    }
    return String(cString: ptr)
  }

  private static func colInt(_ p: OpaquePointer, _ i: Int32) -> Int? {
    guard sqlite3_column_type(p, i) != SQLITE_NULL else { return nil }
    return Int(sqlite3_column_int64(p, i))
  }

  private static func colDouble(_ p: OpaquePointer, _ i: Int32) -> Double? {
    guard sqlite3_column_type(p, i) != SQLITE_NULL else { return nil }
    return sqlite3_column_double(p, i)
  }

  private static func resolveAccount(
    provider: String, session: String, stored: String?,
    bindings: [String: String], hints: [String: String]
  ) -> String? {
    if !session.isEmpty, let label = bindings[provider + "|" + session] {
      return label
    }
    if provider == "Antigravity", !session.isEmpty, let label = hints[session.lowercased()] {
      return label + "（推断）"
    }
    return stored
  }

  private static func readEventRow(
    _ row: OpaquePointer, bindings: [String: String], hints: [String: String]
  ) -> Event {
    let id = colText(row, 0) ?? ""
    let time = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
    let provider = colText(row, 2) ?? ""
    let model = colText(row, 3) ?? ""
    let session = colText(row, 4) ?? ""
    let input = Int(sqlite3_column_int64(row, 5))
    let cached = colInt(row, 6)
    let output = Int(sqlite3_column_int64(row, 7))
    let write = colInt(row, 8)
    let reasoning = colInt(row, 9)
    let storedAccount = colText(row, 10)
    let duration = colInt(row, 11)
    let first = colInt(row, 12)
    let status = colInt(row, 13)
    let baseSource = colText(row, 14) ?? "native"
    let extraSource = colText(row, 15)
    let source = extraSource.map { baseSource + "+" + $0 } ?? baseSource
    let cost = colDouble(row, 16)
    let currency = colText(row, 17)
    let host = colText(row, 18)
    let account = resolveAccount(
      provider: provider, session: session, stored: storedAccount, bindings: bindings, hints: hints)
    return Event(
      id: id, time: time, provider: provider, model: model, session: session,
      input: input, cached: cached, output: output, write: write, reasoning: reasoning,
      account: account, duration: duration, first: first, status: status,
      source: source, cost: cost, currency: currency, host: host)
  }

  private static func appendExcludedProviders(
    _ excluded: Set<String>, clauses: inout [String], args: inout [Any]
  ) {
    let sorted = excluded.filter { !$0.isEmpty }.sorted()
    guard !sorted.isEmpty else { return }
    let placeholders = Array(repeating: "?", count: sorted.count).joined(separator: ",")
    clauses.append("e.provider NOT IN (\(placeholders))")
    args.append(contentsOf: sorted)
  }

  public func hosts(
    from: Date, to: Date, excludedProviders: Set<String> = []
  ) throws -> [String] {
    var result = Set<String>()
    var clauses = [
      "e.time >= ?",
      "e.time < ?",
      "NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)",
      "e.host IS NOT NULL AND e.host != ''",
    ]
    var args: [Any] = [from.timeIntervalSince1970, to.timeIntervalSince1970]
    Self.appendExcludedProviders(excludedProviders, clauses: &clauses, args: &args)
    try db.query(
      "SELECT DISTINCT e.host FROM events e WHERE \(clauses.joined(separator: " AND "))",
      args
    ) { row in
      if let host = Self.colText(row, 0), !host.isEmpty { result.insert(host) }
    }
    return result.sorted()
  }

  public func filterOptions(
    from: Date, to: Date, excludedProviders: Set<String> = [],
    bindings: [String: String] = [:], hints: [String: String] = [:]
  ) throws -> (accounts: [String], models: [String]) {
    let lo = from.timeIntervalSince1970
    let hi = to.timeIntervalSince1970
    var models = Set<String>()
    var modelClauses = [
      "e.time >= ?",
      "e.time < ?",
      "NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)",
      "e.model IS NOT NULL",
    ]
    var modelArgs: [Any] = [lo, hi]
    Self.appendExcludedProviders(excludedProviders, clauses: &modelClauses, args: &modelArgs)
    try db.query(
      "SELECT DISTINCT e.model FROM events e WHERE \(modelClauses.joined(separator: " AND "))",
      modelArgs
    ) { row in
      if let m = Self.colText(row, 0) { models.insert(m) }
    }
    var accounts = Set<String>()
    if !excludedProviders.contains("Antigravity") {
      try db.query(
        """
        SELECT DISTINCT e.session, e.account FROM events e
        WHERE e.provider = 'Antigravity' AND e.time >= ? AND e.time < ?
          AND NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)
        """,
        [lo, hi]
      ) { row in
        let session = Self.colText(row, 0) ?? ""
        let stored = Self.colText(row, 1)
        let resolved = Self.resolveAccount(
          provider: "Antigravity", session: session, stored: stored,
          bindings: bindings, hints: hints)
        accounts.insert(resolved ?? "未知")
      }
    }
    return (accounts.sorted(), models.sorted())
  }

  // One count shared by analytics and paging. Track writes through this connection
  // and commits by other connections, even when the date range is unchanged.
  private struct CountKey: Equatable {
    let from, to: Date
    let provider, model, host: Data
    let excludedProviders: [String]
    let account: String
    let bindings, hints: [String: String]
    let changes: Int64
    let version: Int64
  }
  private var lastCount: (key: CountKey, value: Int)?

  private func countKey(
    _ from: Date, _ to: Date, _ provider: String, _ model: String, _ account: String,
    _ host: String, _ excludedProviders: Set<String>,
    _ bindings: [String: String], _ hints: [String: String]
  ) throws -> CountKey {
    var version: Int64 = 0
    try db.query("PRAGMA data_version") { version = sqlite3_column_int64($0, 0) }
    return CountKey(
      from: from, to: to, provider: Data(provider.utf8), model: Data(model.utf8),
      host: Data(host.utf8),
      excludedProviders: excludedProviders.sorted(),
      account: account, bindings: account.isEmpty ? [:] : bindings,
      hints: account.isEmpty ? [:] : hints,
      changes: sqlite3_total_changes64(db.handle), version: version)
  }

  public func analytics(
    from: Date, to: Date, range: TimeRange,
    provider: String = "", model: String = "", account: String = "", host: String = "",
    excludedProviders: Set<String> = [],
    bindings: [String: String] = [:], hints: [String: String] = [:],
    prices: [Price] = []
  ) throws -> AnalyticsSnapshot {
    defer { db.releaseMemory() }
    var clauses = [
      "e.time >= ?",
      "e.time < ?",
      "NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)",
    ]
    var args: [Any] = [from.timeIntervalSince1970, to.timeIntervalSince1970]
    Self.appendExcludedProviders(excludedProviders, clauses: &clauses, args: &args)
    if !provider.isEmpty {
      clauses.append("e.provider = ?")
      args.append(provider)
    }
    if !model.isEmpty {
      clauses.append("e.model = ?")
      args.append(model)
    }
    if host == Event.localHostFilter {
      clauses.append("(e.host IS NULL OR e.host = '')")
    } else if !host.isEmpty {
      clauses.append("e.host = ?")
      args.append(host)
    }
    let sql = """
      SELECT
        e.time, e.provider, e.model, e.session, e.input, e.cached, e.output, e.write_tokens,
        e.account,
        COALESCE(e.duration, extra.duration),
        COALESCE(e.first_ms, extra.first_ms),
        CASE WHEN e.cost IS NOT NULL THEN e.cost ELSE extra.cost END,
        CASE WHEN e.cost IS NOT NULL THEN e.currency ELSE extra.currency END
      FROM events e
      LEFT JOIN links l ON l.native = e.id
      LEFT JOIN events extra ON l.imported = extra.id
      WHERE \(clauses.joined(separator: " AND "))
      """
    let key = try countKey(from, to, provider, model, account, host, excludedProviders, bindings, hints)
    var acc = AnalyticsAccumulator(range: range, prices: prices)
    let filterAccount = !account.isEmpty
    try db.query(sql, args) { row in
      let prov = Self.colText(row, 1) ?? ""
      let session = Self.colText(row, 3) ?? ""
      let storedAccount = Self.colText(row, 8)
      let resolvedAccount = Self.resolveAccount(
        provider: prov, session: session, stored: storedAccount, bindings: bindings, hints: hints)
      if filterAccount && (resolvedAccount ?? "未知") != account { return }
      acc.include(
        time: Date(timeIntervalSince1970: sqlite3_column_double(row, 0)),
        provider: prov,
        model: Self.colText(row, 2) ?? "",
        account: resolvedAccount,
        input: Int(sqlite3_column_int64(row, 4)),
        cached: Self.colInt(row, 5),
        output: Int(sqlite3_column_int64(row, 6)),
        write: Self.colInt(row, 7),
        duration: Self.colInt(row, 9),
        first: Self.colInt(row, 10),
        cost: Self.colDouble(row, 11),
        currency: Self.colText(row, 12))
    }
    let snapshot = acc.finalize()
    lastCount = (key, snapshot.summary.count)
    return snapshot
  }

  public func requestsPage(
    from: Date, to: Date,
    provider: String = "", model: String = "", account: String = "", host: String = "",
    excludedProviders: Set<String> = [],
    sortKey: RequestSortKey = .time, ascending: Bool = false,
    page: Int = 0, pageSize: Int = 50,
    bindings: [String: String] = [:], hints: [String: String] = [:]
  ) throws -> RequestsPage {
    defer { db.releaseMemory() }
    let ps = max(1, pageSize)
    var clauses = [
      "e.time >= ?",
      "e.time < ?",
      "NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)",
    ]
    var args: [Any] = [from.timeIntervalSince1970, to.timeIntervalSince1970]
    Self.appendExcludedProviders(excludedProviders, clauses: &clauses, args: &args)
    if !provider.isEmpty {
      clauses.append("e.provider = ?")
      args.append(provider)
    }
    if !model.isEmpty {
      clauses.append("e.model = ?")
      args.append(model)
    }
    if host == Event.localHostFilter {
      clauses.append("(e.host IS NULL OR e.host = '')")
    } else if !host.isEmpty {
      clauses.append("e.host = ?")
      args.append(host)
    }
    let whereSQL = clauses.joined(separator: " AND ")
    let dir = ascending ? "ASC" : "DESC"
    let orderSQL: String
    switch sortKey {
    case .time:
      orderSQL = "e.time \(dir), e.id \(dir)"
    case .input:
      orderSQL = "e.input \(dir), e.id \(dir)"
    case .hitRate:
      orderSQL =
        "CASE WHEN e.input > 0 THEN CAST(COALESCE(e.cached, 0) AS REAL) / e.input ELSE -1.0 END \(dir), e.id \(dir)"
    case .duration:
      orderSQL = "COALESCE(e.duration, extra.duration, -1) \(dir), e.id \(dir)"
    }
    let selectCols = """
      e.id, e.time, e.provider, e.model, e.session, e.input, e.cached, e.output,
      e.write_tokens, e.reasoning, e.account,
      COALESCE(e.duration, extra.duration),
      COALESCE(e.first_ms, extra.first_ms),
      COALESCE(e.status, extra.status),
      e.source, extra.source,
      CASE WHEN e.cost IS NOT NULL THEN e.cost ELSE extra.cost END,
      CASE WHEN e.cost IS NOT NULL THEN e.currency ELSE extra.currency END,
      e.host
      """

    let key = try countKey(from, to, provider, model, account, host, excludedProviders, bindings, hints)
    func matches(_ row: OpaquePointer) -> Bool {
      let resolved = Self.resolveAccount(
        provider: Self.colText(row, 0) ?? "", session: Self.colText(row, 1) ?? "",
        stored: Self.colText(row, 2), bindings: bindings, hints: hints)
      return (resolved ?? "未知") == account
    }

    var totalCount = 0
    if let lastCount, lastCount.key == key {
      totalCount = lastCount.value
    } else if account.isEmpty {
      try db.query("SELECT COUNT(*) FROM events e WHERE \(whereSQL)", args) { row in
        totalCount = Int(sqlite3_column_int64(row, 0))
      }
    } else {
      try db.query("SELECT e.provider, e.session, e.account FROM events e WHERE \(whereSQL)", args) {
        if matches($0) { totalCount += 1 }
      }
    }
    lastCount = (key, totalCount)
    guard totalCount > 0 else {
      return RequestsPage(items: [], totalCount: 0, page: 0, pageSize: ps)
    }
    let clampedPage = max(0, min(page, (totalCount - 1) / ps))
    if account.isEmpty {
      let pageSQL = """
        SELECT \(selectCols)
        FROM events e
        LEFT JOIN links l ON l.native = e.id
        LEFT JOIN events extra ON l.imported = extra.id
        WHERE \(whereSQL)
        ORDER BY \(orderSQL)
        LIMIT ? OFFSET ?
        """
      var items = [Event]()
      items.reserveCapacity(ps)
      try db.query(pageSQL, args + [ps, clampedPage * ps]) { row in
        items.append(Self.readEventRow(row, bindings: bindings, hints: hints))
      }
      return RequestsPage(items: items, totalCount: totalCount, page: clampedPage, pageSize: ps)
    }

    // Only duration sorting needs supplemental rows. Stop stepping SQLite as
    // soon as the requested page is full, retaining at most one page of IDs.
    let joins = sortKey == .duration
      ? "LEFT JOIN links l ON l.native = e.id LEFT JOIN events extra ON l.imported = extra.id"
      : ""
    let keySQL = """
      SELECT e.provider, e.session, e.account, e.id
      FROM events e \(joins)
      WHERE \(whereSQL)
      ORDER BY \(orderSQL)
      """
    var skip = clampedPage * ps
    var pageIDs = [String]()
    enum PageComplete: Error { case done }
    do {
      try db.query(keySQL, args) { row in
        guard matches(row) else { return }
        if skip > 0 { skip -= 1; return }
        if let id = Self.colText(row, 3) { pageIDs.append(id) }
        if pageIDs.count == ps { throw PageComplete.done }
      }
    } catch PageComplete.done {}
    var byID = [String: Event](minimumCapacity: pageIDs.count)
    for chunkStart in stride(from: 0, to: pageIDs.count, by: 400) {
      let chunk = Array(pageIDs[chunkStart..<min(chunkStart + 400, pageIDs.count)])
      let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
      let fetchSQL = """
        SELECT \(selectCols)
        FROM events e
        LEFT JOIN links l ON l.native = e.id
        LEFT JOIN events extra ON l.imported = extra.id
        WHERE e.id IN (\(placeholders))
        """
      try db.query(fetchSQL, chunk) { row in
        let event = Self.readEventRow(row, bindings: bindings, hints: hints)
        byID[event.id] = event
      }
    }
    let items = pageIDs.compactMap { byID[$0] }
    return RequestsPage(items: items, totalCount: totalCount, page: clampedPage, pageSize: ps)
  }

  public func openCodexCursor() throws -> OpenCodexCursor? { try db.get("supplement:oc") }
  public func ccSwitchCursor() throws -> CCSwitchCursor? { try db.get("supplement:cc") }

  private func saveCursor(_ cursor: SupplementCursor) throws {
    switch cursor {
    case .openCodex(let value):
      if try openCodexCursor() != value { try db.put("supplement:oc", value) }
    case .ccSwitch(let value):
      if try ccSwitchCursor() != value { try db.put("supplement:cc", value) }
    }
  }

  public private(set) var recent: [URL] = []
  private let db: Database
  private let databaseURL: URL
  public init(directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent("usage.sqlite")
    databaseURL = url
    db = try Database(url.path)
  }
  public func events(from: Date, to: Date) throws -> [Event] {
    try events(from: from, to: to, limit: nil, offset: 0)
  }
  public func events(from: Date, to: Date, limit: Int?, offset: Int = 0) throws -> [Event] {
    let paging = limit.map { "LIMIT \(max(0,$0)) OFFSET \(max(0,offset))" } ?? ""
    var arr = [Event]()
    try visitEvents(from: from, to: to, paging: paging) { arr.append($0) }
    return arr
  }
  public func summary(from: Date, to: Date, prices: [Price]) throws -> Summary {
    try analytics(from: from, to: to, range: .all, prices: prices).summary
  }
  private func visitEvents(from: Date, to: Date, paging: String, body: (Event) -> Void) throws {
    try db.query(
      """
      SELECT
        e.id, e.time, e.provider, e.model, e.session, e.input, e.cached, e.output,
        e.write_tokens, e.reasoning, e.account,
        COALESCE(e.duration, extra.duration),
        COALESCE(e.first_ms, extra.first_ms),
        COALESCE(e.status, extra.status),
        e.source, extra.source,
        CASE WHEN e.cost IS NOT NULL THEN e.cost ELSE extra.cost END,
        CASE WHEN e.cost IS NOT NULL THEN e.currency ELSE extra.currency END,
        e.host
      FROM events e
      LEFT JOIN links l ON l.native = e.id
      LEFT JOIN events extra ON l.imported = extra.id
      WHERE e.time >= ? AND e.time < ? AND NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)
      ORDER BY e.time DESC, e.id DESC \(paging)
      """,
      [from.timeIntervalSince1970, to.timeIntervalSince1970]
    ) { row in
      body(Self.readEventRow(row, bindings: [:], hints: [:]))
    }
  }
  public func todayAnalytics(
    from: Date, to: Date, prices: [Price],
    excludedProviders: Set<String> = [],
    bindings: [String: String] = [:], hints: [String: String] = [:]
  ) throws -> AnalyticsSnapshot {
    try analytics(
      from: from, to: to, range: .day1, excludedProviders: excludedProviders,
      bindings: bindings, hints: hints, prices: prices)
  }
  public func remotePricing() throws -> RemotePricingSnapshot? {
    try db.get("remote_pricing")
  }

  public func saveRemotePricing(_ snapshot: RemotePricingSnapshot) throws {
    try db.put("remote_pricing", snapshot)
  }

  public func pruneEvents(olderThanDays days: Int, now: Date = Date()) throws -> Int {
    guard days > 0 else { return 0 }
    let cutoff = now.addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970
    let count = try db.transaction {
      try db.query("DELETE FROM events WHERE time < ?", [cutoff])
      let deleted = Int(sqlite3_changes(db.handle))
      try db.exec("""
        DELETE FROM links WHERE native NOT IN (SELECT id FROM events)
          OR imported NOT IN (SELECT id FROM events)
        """)
      try db.exec("""
        DELETE FROM records WHERE key GLOB 'codex_alias:*'
          AND NOT EXISTS (SELECT 1 FROM events WHERE id = json_extract(CAST(records.value AS TEXT), '$'))
        """)
      return deleted
    }
    if count > 0 {
      do {
        modelCache = nil
        if count > 500 { try db.exec("VACUUM") }
        try checkpointAndShrink()
      } catch {
        // The deletion already committed. Callers must still refresh the visible rows.
        throw PruneCompactionError(deletedCount: count)
      }
    }
    return count
  }

  public func checkpointAndShrink() throws {
    try db.exec("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA shrink_memory;")
    db.releaseMemory()
  }
  public func backup(to destination: URL) throws {
    let fm = FileManager.default
    let srcResolved = databaseURL.standardizedFileURL.resolvingSymlinksInPath().path
    let dstResolved = destination.standardizedFileURL.resolvingSymlinksInPath().path
    let forbidden = Set([srcResolved, srcResolved + "-wal", srcResolved + "-shm"])
    guard !forbidden.contains(dstResolved) else {
      throw StoreError.invalidBackupDestination
    }
    // Reject overwriting a destination that has active sibling WAL/SHM files to avoid corrupt recovery.
    for sidecar in [dstResolved + "-wal", dstResolved + "-shm"] {
      guard !fm.fileExists(atPath: sidecar) else {
        throw StoreError.invalidBackupDestination
      }
    }

    let parent = destination.deletingLastPathComponent()
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    let tempURL = parent.appendingPathComponent(".aiusage-backup-\(UUID().uuidString).sqlite")
    defer {
      try? fm.removeItem(at: tempURL)
      try? fm.removeItem(at: URL(fileURLWithPath: tempURL.path + "-wal"))
      try? fm.removeItem(at: URL(fileURLWithPath: tempURL.path + "-shm"))
    }

    // Atomically create the temporary backup file with strict 0600 permissions before writing any data.
    let fd = open(tempURL.path, O_CREAT | O_EXCL | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw StoreError.backupFailed }
    let chmodOk = fchmod(fd, S_IRUSR | S_IWUSR) == 0
    close(fd)
    guard chmodOk else { throw StoreError.backupFailed }

    var dstHandle: OpaquePointer?
    guard
      sqlite3_open_v2(tempURL.path, &dstHandle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      let dst = dstHandle
    else {
      if let dstHandle { sqlite3_close(dstHandle) }
      throw StoreError.backupFailed
    }
    var closed = false
    defer { if !closed { sqlite3_close(dst) } }

    guard let backup = sqlite3_backup_init(dst, "main", db.handle, "main") else {
      throw StoreError.backupFailed
    }
    let stepResult = sqlite3_backup_step(backup, -1)
    let finishResult = sqlite3_backup_finish(backup)
    guard stepResult == SQLITE_DONE && finishResult == SQLITE_OK else {
      throw StoreError.backupFailed
    }

    var checkStmt: OpaquePointer?
    guard sqlite3_prepare_v2(dst, "PRAGMA integrity_check;", -1, &checkStmt, nil) == SQLITE_OK,
      let check = checkStmt
    else {
      throw StoreError.backupFailed
    }
    let ok =
      sqlite3_step(check) == SQLITE_ROW
      && sqlite3_column_text(check, 0).map({ String(cString: $0) }) == "ok"
    sqlite3_finalize(check)
    guard ok else { throw StoreError.backupFailed }

    sqlite3_close(dst)
    closed = true

    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)

    if fm.fileExists(atPath: destination.path) {
      _ = try fm.replaceItemAt(
        destination, withItemAt: tempURL, backupItemName: nil, options: .usingNewMetadataOnly)
    } else {
      try fm.moveItem(at: tempURL, to: destination)
    }

    // Enforce and verify final destination file permissions are strictly 0600.
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    let attrs = try fm.attributesOfItem(atPath: destination.path)
    guard let perms = attrs[.posixPermissions] as? NSNumber, (perms.uint16Value & 0o777) == 0o600
    else {
      throw StoreError.backupFailed
    }
  }
  public func clearQuotaCache() throws {
    try db.transaction {
      try db.query(
        "DELETE FROM records WHERE key IN ('quotas', 'quota_history', 'quota_forecast_history')")
    }
    try checkpointAndShrink()
  }
  func samples() throws -> [String: [QuotaHistorySample]] {
    try db.get("quota_history") ?? [:]
  }
  private struct ProfileCacheKey: Equatable {
    let days: Int
    let dayStart: Date
    let changes: Int64
    let version: Int64
  }
  private var cachedActivityProfiles: (key: ProfileCacheKey, value: [String: UsageActivityProfile])?

  public func forecastHistory() throws -> [String: [QuotaHistorySample]] {
    try db.get("quota_forecast_history") ?? [:]
  }

  /// Streaming SQLite aggregation cached by database version & calendar day (zero intermediate arrays).
  public func usageActivityProfiles(
    days: Int = 30, now: Date = Date(), calendar: Calendar = .current
  ) throws -> [String: UsageActivityProfile] {
    var version: Int64 = 0
    try db.query("PRAGMA data_version") { version = sqlite3_column_int64($0, 0) }
    let dayStart = calendar.startOfDay(for: now)
    let key = ProfileCacheKey(
      days: max(1, days), dayStart: dayStart,
      changes: sqlite3_total_changes64(db.handle), version: version)
    if let cached = cachedActivityProfiles, cached.key == key {
      return cached.value
    }

    let cutoff = now.addingTimeInterval(-Double(max(1, days)) * 86400).timeIntervalSince1970
    let hi = now.timeIntervalSince1970
    var perProvider = [String: UsageActivityProfile.Accumulator]()
    var allAcc = UsageActivityProfile.Accumulator(provider: "_all")
    try db.query(
      """
      SELECT e.provider, e.time, e.input, e.cached, e.output
      FROM events e
      WHERE e.time >= ? AND e.time <= ?
        AND NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)
      """,
      [cutoff, hi]
    ) { row in
      let provider = Self.colText(row, 0) ?? ""
      let time = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
      let input = Int(sqlite3_column_int64(row, 2))
      let cached = Self.colInt(row, 3)
      let output = Int(sqlite3_column_int64(row, 4))
      let w = UsageActivityProfile.weightedTokens(input: input, cached: cached, output: output)
      if !provider.isEmpty {
        if perProvider[provider] == nil {
          perProvider[provider] = UsageActivityProfile.Accumulator(provider: provider)
        }
        perProvider[provider]?.add(time: time, weightedTokens: w, calendar: calendar)
      }
      allAcc.add(time: time, weightedTokens: w, calendar: calendar)
    }
    var result = [String: UsageActivityProfile]()
    for (prov, acc) in perProvider {
      result[prov] = acc.finalize()
    }
    result["_all"] = allAcc.finalize()
    cachedActivityProfiles = (key, result)
    return result
  }

  /// Exact time-window weighted token total for a single provider (used for single-pool calibration only).
  public func weightedTokens(provider: String, from: Date, to: Date) throws -> Double {
    guard to > from, !provider.isEmpty else { return 0 }
    var total = 0.0
    try db.query(
      """
      SELECT e.input, e.cached, e.output
      FROM events e
      WHERE e.provider = ? AND e.time >= ? AND e.time <= ?
        AND NOT EXISTS(SELECT 1 FROM links WHERE imported = e.id)
      """,
      [provider, from.timeIntervalSince1970, to.timeIntervalSince1970]
    ) { row in
      let input = Int(sqlite3_column_int64(row, 0))
      let cached = Self.colInt(row, 1)
      let output = Int(sqlite3_column_int64(row, 2))
      total += UsageActivityProfile.weightedTokens(input: input, cached: cached, output: output)
    }
    return total
  }
  public func observe(_ quota: Quota, now: Date = Date()) throws -> Quota {
    try observeBatch([quota], now: now)[0]
  }

  public func observeBatch(_ quotas: [Quota], now: Date = Date()) throws -> [Quota] {
    guard !quotas.isEmpty else { return [] }
    let previous = try samples()
    var history = previous
    let previousForecast = try forecastHistory()
    var longHistory = previousForecast
    let cutoff = now.addingTimeInterval(-21600)
    history = history.mapValues { $0.filter { $0.time >= cutoff && $0.time <= now } }
      .filter { !$0.value.isEmpty }
    let longCutoff = now.addingTimeInterval(-QuotaHistoryCompactor.retentionSeconds)
    longHistory = longHistory
      .mapValues { QuotaHistoryCompactor.compact($0, now: now) }
      .filter { !$0.value.isEmpty }
    let results = quotas.map { quota in
      var result = quota
      let scope = [quota.id, quota.accountId ?? "", quota.sourceTag ?? ""].joined(separator: "|")
      for (i, b) in quota.buckets.enumerated() {
        let key = scope + "|" + b.name
        var series = history[key] ?? []
        if quota.time >= cutoff && quota.time <= now
          && quota.time > (series.last?.time ?? .distantPast)
        {
          series.append(.init(time: quota.time, remaining: b.remaining))
          series = Array(series.suffix(24))
          history[key] = series
        }
        let forecastKey = QuotaForecastEngine.seriesKey(quota: quota, bucketName: b.name)
        var longSeries = longHistory[forecastKey] ?? []
        if quota.time >= longCutoff && quota.time <= now
          && quota.time > (longSeries.last?.time ?? .distantPast)
        {
          longSeries.append(.init(time: quota.time, remaining: b.remaining))
          longHistory[forecastKey] = QuotaHistoryCompactor.compact(longSeries, now: now)
        }
        let estimate = BurnRateCalculator.estimate(
          samples: series.filter { $0.time <= quota.time },
          currentRemaining: b.remaining, now: quota.time)
        result.buckets[i].burnRatePerHour = estimate?.ratePerHour
        result.buckets[i].estimatedDepletion = estimate?.depletion
      }
      return result
    }
    if longHistory != previousForecast || history != previous {
      try db.transaction {
        if longHistory != previousForecast { try db.put("quota_forecast_history", longHistory) }
        if history != previous { try db.put("quota_history", history) }
      }
    }
    return results
  }
  func cursorKeys() throws -> Set<String> {
    var keys = Set<String>()
    try db.query("SELECT key FROM records WHERE key GLOB 'cursor:*' OR key GLOB 'file:*'") {
      keys.insert(String(cString: sqlite3_column_text($0, 0)))
    }
    return keys
  }
  public func quotas() throws -> [Quota] { try db.get("quotas") ?? [] }
  public func persist(_ quotas: [Quota]) throws { try db.put("quotas", quotas) }
  public func history(
    _ items: [Event], commit: Bool, expected: ImportReport? = nil, cursor: SupplementCursor? = nil
  ) throws -> ImportReport
  {
    if items.isEmpty, commit, let cursor, expected == nil {
      try saveCursor(cursor)
      return ImportReport()
    }
    var addedModels = Set<String>()
    let report = try db.transaction {
      var report = ImportReport()
      var used = Set<String>()
      for e in items {
        report.incoming += 1
        if e.input == 0 && e.output == 0 { report.missing += 1 }
        var exists = false
        try db.query("SELECT 1 FROM events WHERE id=?", [e.id]) { _ in exists = true }
        if exists {
          report.duplicates += 1
          continue
        }
        let t = e.time.timeIntervalSince1970
        let radius = e.provider == "Antigravity" ? 1.0 : 120.0 + Double(e.duration ?? 0) / 1000
        var candidates = [Event]()
        try db.query(
          "SELECT value FROM events WHERE signature=? AND time BETWEEN ? AND ? AND source='native' AND NOT EXISTS(SELECT 1 FROM links WHERE native=events.id)",
          [e.signature, t - radius, t + radius]
        ) {
          let item: Event = try db.decoded($0)
          if !used.contains(item.id) && (e.input > 0 || e.output > 0) { candidates.append(item) }
        }
        if candidates.count > 1 {
          report.conflicts += 1
          continue
        }
        if let match = candidates.first {
          used.insert(match.id)
          report.linked += 1
          if commit {
            try db.write(e)
            try db.link(native: match.id, imported: e.id)
            addedModels.insert(e.model)
          }
          report.duplicates += 1
          continue
        }
        report.inserted += 1
        if commit {
          try db.write(e)
          addedModels.insert(e.model)
        }
      }
      if let expected, expected.summary != report.summary { throw StoreError.database }
      if commit, let cursor { try saveCursor(cursor) }
      return report
    }
    if let modelCache, !addedModels.isEmpty {
      self.modelCache = addedModels.union(modelCache).sorted()
    }
    return report
  }
  private func reconcile(_ event: Event) throws {
    guard event.source == "native", event.input > 0 || event.output > 0 else { return }
    var choices = [String]()
    let t = event.time.timeIntervalSince1970
    try db.query(
      """
      SELECT value FROM events e WHERE e.signature=? AND e.time BETWEEN ? AND ?
      AND e.source!='native' AND NOT EXISTS(SELECT 1 FROM links WHERE imported=e.id OR native=?)
      """, [event.signature, t - 86400, t + 120, event.id]
    ) { p in
      let e: Event = try db.decoded(p)
      let radius = e.provider == "Antigravity" ? 1.0 : 120.0 + Double(e.duration ?? 0) / 1000
      if abs(t - e.time.timeIntervalSince1970) <= radius { choices.append(e.id) }
    }
    if choices.count == 1 { try db.link(native: event.id, imported: choices[0]) }
  }
  private struct TimingEntry: Codable {
    var eventID: String?
    var end: Int64?
    var sample: CodexLogs.Sample?
    var timestamp: Int64 { end ?? sample?.start ?? 0 }
  }

  private func updateTiming(_ event: Event, duration: Int, first: Int) throws {
    var updated = event
    updated.duration = duration
    updated.first = first
    try db.query("UPDATE events SET duration=?, first_ms=?, value=? WHERE id=?",
      [duration, first, try JSONEncoder().encode(updated), event.id])
  }

  // Keep a durable alias for upgraded v1 rows. A second force scan must still find
  // the original linked ID after duration is populated and the timing cache expires.
  private func pairLegacy(_ request: String, legacy: String) throws -> Event? {
    guard request != legacy else { return nil }
    var old: Event?
    try db.query("SELECT value FROM events WHERE id=? AND source='native'", [legacy]) {
      old = try db.decoded($0)
    }
    guard let old else { return nil }
    var duplicate: Event?
    try db.query("SELECT value FROM events WHERE id=? AND source='native'", [request]) {
      duplicate = try db.decoded($0)
    }
    if let duplicate {
      guard duplicate.session == old.session, duplicate.host == old.host else { return nil }
      if old.duration == nil, let duration = duplicate.duration, let first = duplicate.first {
        try updateTiming(old, duration: duration, first: first)
      }
      try db.query("UPDATE OR IGNORE links SET native=? WHERE native=?", [legacy, request])
      try db.query("DELETE FROM links WHERE native=?", [request])
      try db.query("DELETE FROM events WHERE id=? AND source='native'", [request])
    }
    try db.put("codex_alias:" + request, legacy)
    return old
  }

  private func writeRequest(_ event: Event, legacyID: String?, coldStart: Bool,
    claimed: Set<String>) throws -> String {
    let aliasKey = "codex_alias:" + event.id
    let alias: String? = try db.get(aliasKey)
    var existing: Event?
    if alias == nil, let legacyID {
      existing = try pairLegacy(event.id, legacy: legacyID)
    }
    if existing == nil {
      try db.query("SELECT value FROM events WHERE id=?", [alias ?? event.id]) {
        existing = try db.decoded($0)
      }
    }
    if existing == nil && legacyID == nil && coldStart {
      let t = event.time.timeIntervalSince1970
      var matches: [Event] = []
      try db.query("""
        SELECT value FROM events WHERE signature=? AND session=? AND time BETWEEN ? AND ?
        AND source='native' AND id LIKE 'codex-%' AND duration IS NULL AND host IS ?
        """, [event.signature, event.session, t - 2, t + 600, event.host ?? NSNull()]) {
        guard matches.count < 2 else { return }
        let match: Event = try db.decoded($0)
        if !claimed.contains(match.id) { matches.append(match) }
      }
      if matches.count == 1 {
        existing = matches[0]
        try db.put(aliasKey, matches[0].id)
      }
    }
    guard let existing else {
      try db.write(event)
      return event.id
    }
    if existing.duration == nil, let duration = event.duration, let first = event.first {
      try updateTiming(existing, duration: duration, first: first)
    }
    return existing.id
  }

  private let cacheKey = "codex_timing_cache_v1"

  private func saveTiming(_ entries: [String: TimingEntry], since: Int64) throws {
    var cache = entries.filter { $0.value.timestamp >= since }
    if cache.count > 4000 {
      cache = Dictionary(uniqueKeysWithValues: cache.sorted { $0.value.timestamp > $1.value.timestamp }
        .prefix(4000).map { ($0.key, $0.value) })
    }
    try db.put(cacheKey, cache)
    try db.put(cacheKey + ":oldest", cache.values.map(\.timestamp).min() ?? Int64.max)
  }

  private func persistPending(_ requests: [String: TimingEntry], since: Int64) throws {
    guard !requests.isEmpty else { return }
    var cache: [String: TimingEntry] = try db.get(cacheKey) ?? [:]
    for (key, request) in requests {
      cache[key, default: TimingEntry()].eventID = request.eventID
      cache[key]?.end = request.end
    }
    try saveTiming(cache, since: since)
    // A restart between file commit and log polling must retry already matched pairs.
    try db.put(cacheKey + ":dirty", true)
  }

  private func calibrate(home: URL, extra: [URL], fresh: Set<String>, since: Int64) throws -> Int {
    var roots = Set([home.appendingPathComponent(".codex")])
    for root in extra {
      roots.insert(root)
      roots.insert(root.appendingPathComponent(".codex"))
      if ["sessions", "archived_sessions"].contains(root.lastPathComponent) {
        roots.insert(root.deletingLastPathComponent())
      }
    }
    var samples: [String: CodexLogs.Sample] = [:]
    var cursors: [String: CodexLogsCursor] = [:]
    for root in roots {
      let url = root.appendingPathComponent("logs_2.sqlite").standardizedFileURL
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      let key = "codex_logs:" + CodexTimingHint.sessionKey(url.path)
      let old: CodexLogsCursor = try db.get(key) ?? CodexLogsCursor()
      var cursor = old
      samples.merge(CodexLogs.read(url, cursor: &cursor, since: since)) { current, _ in current }
      if cursor != old { cursors[key] = cursor }
    }

    var changed = 0
    let expiry: Int64? = try db.get(cacheKey + ":oldest")
    let dirty: Bool = try db.get(cacheKey + ":dirty") ?? false
    let refresh = dirty || !samples.isEmpty || (expiry.map { $0 < since } ?? false)
    guard refresh || !cursors.isEmpty else { return 0 }
    try db.transaction {
      for (key, cursor) in cursors { try db.put(key, cursor) }
      guard refresh else { return }
      var cache: [String: TimingEntry] = try db.get(cacheKey) ?? [:]
      cache = cache.filter { $0.value.timestamp >= since }
      for (key, var sample) in samples {
        if let old = cache[key]?.sample, old.start == sample.start {
          sample.first = [old.first, sample.first].compactMap { $0 }.min()
        }
        cache[key, default: TimingEntry()].sample = sample
      }
      for key in Array(cache.keys) {
        guard let entry = cache[key], let id = entry.eventID, let sample = entry.sample,
          let first = sample.first, let end = entry.end,
          let timing = CodexTimingHint.timing(start: sample.start, first: first, end: end)
        else { continue }
        var event: Event?
        let alias: String? = try db.get("codex_alias:" + id)
        try db.query("SELECT value FROM events WHERE id=? AND source='native' AND host IS NULL", [alias ?? id]) {
          event = try db.decoded($0)
        }
        if let event, event.duration != timing.duration || event.first != timing.first {
          try updateTiming(event, duration: timing.duration, first: timing.first)
          if !fresh.contains(key) { changed += 1 }
        }
        cache.removeValue(forKey: key)
      }
      try saveTiming(cache, since: since)
      if dirty { try db.put(cacheKey + ":dirty", false) }
    }
    return changed
  }

  // Cache only stamps, never the decoded parser state or raw session paths.
  private var scanStamps = [String: String]()
  private var scanVersion: Int64?

  public func scan(
    home: URL, extra: [URL] = [], remotes: [RemoteScanSource] = [], force: Bool = false
  ) throws -> Scan {
    try autoreleasepool { try scanFiles(home: home, extra: extra, remotes: remotes, force: force) }
  }

  private func scanFiles(
    home: URL, extra: [URL], remotes: [RemoteScanSource], force: Bool
  ) throws -> Scan {
    var version: Int64 = 0
    try db.query("PRAGMA data_version") { version = sqlite3_column_int64($0, 0) }
    if scanVersion != version || force { scanStamps.removeAll() }
    scanVersion = version
    var report = Scan()
    let since = Int64(Date().addingTimeInterval(-72 * 3600).timeIntervalSince1970 * 1000)
    var fresh = Set<String>()
    var hasImports: Bool?
    var obsolete = try cursorKeys()
    var complete = true
    recent = []
    let fm = FileManager.default
    struct ScanRoot {
      let url: URL
      let host: String?
      let defaultAgyAccount: String?
    }
    func homeRoots(base: URL, host: String?, defaultAgyAccount: String?) -> [ScanRoot] {
      let standard = [
        ".codex/sessions", ".codex/archived_sessions", ".claude/projects", ".gemini/antigravity/conversations",
        ".gemini/antigravity-cli/conversations",
      ].map { ScanRoot(url: base.appendingPathComponent($0), host: host, defaultAgyAccount: defaultAgyAccount) }
      let profiles = base.appendingPathComponent(".t3/userdata/providers/antigravity")
      let profileDirs = try? fm.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)
      if profileDirs == nil && (access(profiles.path, F_OK) == 0 || errno != ENOENT) {
        complete = false
      }
      let acp = (profileDirs ?? []).map {
        ScanRoot(
          url: $0.appendingPathComponent("antigravity-acp/conversations"),
          host: host, defaultAgyAccount: defaultAgyAccount)
      }
      return standard + acp
    }
    var scanRoots = homeRoots(base: home, host: nil, defaultAgyAccount: nil)
    scanRoots += extra.map { ScanRoot(url: $0, host: nil, defaultAgyAccount: nil) }
    for remote in remotes {
      scanRoots += homeRoots(
        base: remote.home, host: remote.host, defaultAgyAccount: remote.defaultAgyAccount)
    }
    for entry in scanRoots {
      let root = entry.url
      if !fm.fileExists(atPath: root.path) {
        if access(root.path, F_OK) != 0 && errno != ENOENT { complete = false }
        continue
      }
      guard
        let it = fm.enumerator(
          at: root, includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants],
          errorHandler: { _, _ in
            complete = false
            return true
          })
      else {
        complete = false
        continue
      }
      let metaTag = (entry.host ?? "") + "|" + (entry.defaultAgyAccount ?? "")
      for case let url as URL in it {
        try Task.checkCancellation()
        let claudeProject = url.path.contains("/.claude/projects/")
        let agy = !claudeProject && url.pathExtension == "db"
        guard agy || url.pathExtension == "jsonl",
          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { continue }
        let claude = !agy && (claudeProject ||
          (extra.contains(root) && Claude.isClaudeJSONL(url)))
        let kind = agy ? "Antigravity" : claude ? "Claude Code" : "Codex"
        report.counts[kind, default: 0] += 1
        do {
          let key = "cursor:" + Data(SHA256.hash(data: Data(url.path.utf8))).base64EncodedString()
          obsolete.remove(key)
          obsolete.remove("file:" + url.path)
          let attrs = try fm.attributesOfItem(atPath: url.path)
          func fingerprint(_ a: [FileAttributeKey: Any]) -> String {
            "\(a[.systemFileNumber] ?? 0)-\(a[.size] ?? 0)-\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
          }
          var stamp = fingerprint(attrs)
          if agy, let wal = try? fm.attributesOfItem(atPath: url.path + "-wal") {
            stamp += fingerprint(wal)
          }
          let fileMetaTag = claude ? (metaTag + "|parser:claude-v1") : metaTag
          if !fileMetaTag.isEmpty && fileMetaTag != "|" {
            stamp += "|meta:" + fileMetaTag
          }
          if entry.host == nil, recent.count < 48, let modified = attrs[.modificationDate] as? Date,
            Date().timeIntervalSince(modified) < 3600
          {
            recent.append(url)
            if agy { recent.append(URL(fileURLWithPath: url.path + "-wal")) }
          }
          if !force && scanStamps[key] == stamp { continue }
          let old: FileState? = try db.get(key)
          if !force && old?.stamp == stamp {
            if scanStamps.count < 2048 { scanStamps[key] = stamp }
            continue
          }
          var cursor = old?.cursor ?? Cursor()
          let oldMeta = old?.stamp.components(separatedBy: "|meta:").dropFirst().joined(separator: "|meta:") ?? ""
          let newMeta = stamp.components(separatedBy: "|meta:").dropFirst().joined(separator: "|meta:")
          if force || old?.stamp.split(separator: "-").first != stamp.split(separator: "-").first
            || oldMeta != newMeta
          {
            cursor = Cursor()
          }
          var coldStart = false
          var aliases: [String: String] = [:]
          var hints: [String: CodexTimingHint] = [:]
          var events = try autoreleasepool {
            if claude { return try Claude.read(url, cursor: &cursor) }
            if agy { return try AGY.read(url, cursor: &cursor) }
            let result = try Codex.readDetailed(url, cursor: &cursor)
            coldStart = result.coldStart
            aliases = result.legacyAliases
            for hint in result.timingHints { hints[hint.eventID] = hint }
            return result.events
          }
          if entry.host != nil || (agy && entry.defaultAgyAccount != nil) {
            for idx in events.indices {
              if let host = entry.host { events[idx].host = host }
              if agy, events[idx].account == nil, let acc = entry.defaultAgyAccount, !acc.isEmpty {
                events[idx].account = acc
              }
            }
          }
          // A native-only database can require a full scan to prove there are
          // no imports. Idle scans and metadata-only changes need no reconciliation.
          if !events.isEmpty, hasImports == nil {
            var found = false
            try db.query("SELECT 1 FROM events WHERE source!='native' LIMIT 1") { _ in found = true }
            hasImports = found
          }
          var pending: [String: TimingEntry] = [:]
          var paired = 0
          // Claim all events parsed in this batch (including token_count-only legacy lines)
          // so fallback matching never merges two distinct requests from the same scan.
          var claimed = Set(events.map(\.id)).union(hints.values.compactMap(\.legacyID))
          try db.transaction {
            for (request, legacy) in aliases {
              if try pairLegacy(request, legacy: legacy) != nil { paired += 1 }
            }
            for event in events {
              if let hint = hints[event.id] {
                let id = try writeRequest(event, legacyID: hint.legacyID, coldStart: coldStart, claimed: claimed)
                claimed.insert(id)
                if entry.host == nil, !event.session.isEmpty, let stem = hint.stem, hint.completedMs >= since {
                  pending[CodexTimingHint.sessionKey(event.session) + stem] =
                    TimingEntry(eventID: id, end: hint.completedMs)
                }
                if id != event.id { continue }
              } else {
                try db.write(event)
              }
              if hasImports == true { try reconcile(event) }
            }
            try persistPending(pending, since: since)
            try db.put(key, FileState(stamp: stamp, cursor: cursor))
          }
          fresh.formUnion(pending.keys)
          if scanStamps.count < 2048 || scanStamps[key] != nil { scanStamps[key] = stamp }
          if !events.isEmpty, let cached = modelCache {
            let newModels = Set(events.map(\.model)).subtracting(cached)
            if !newModels.isEmpty {
              modelCache = newModels.union(cached).sorted()
            }
          }
          report.changes += events.count + paired
        } catch { report.errors[kind, default: 0] += 1 }
      }
    }
    report.changes += try calibrate(home: home, extra: extra, fresh: fresh, since: since)
    if complete && report.errors.isEmpty && !obsolete.isEmpty {
      try db.transaction {
        for key in obsolete {
          scanStamps.removeValue(forKey: key)
          try db.query("DELETE FROM records WHERE key=?", [key])
        }
      }
    }
    return report
  }
}
