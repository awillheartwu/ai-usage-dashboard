import CoreFoundation
import CryptoKit
import Foundation
import SQLite3

private struct RecentIdentity: Codable, Equatable, Sendable {
  let key: String
  let count: Int
}

public struct OpenCodexCursor: Codable, Sendable, Equatable {
  public let inode: UInt64
  public let offset: UInt64
  public let prefixHash: String
  public let size: UInt64
  public let contentHash: String?

  public init(
    inode: UInt64, offset: UInt64, prefixHash: String, size: UInt64,
    contentHash: String? = nil
  ) {
    self.inode = inode
    self.offset = offset
    self.prefixHash = prefixHash
    self.size = size
    self.contentHash = contentHash
  }
  fileprivate var maxTimestamp: Double?
  fileprivate var atMaxTimestamp: [RecentIdentity]?
}

public struct CCSwitchCursor: Codable, Sendable, Equatable {
  public let inode: UInt64
  public let lastRowID: Int64
  public let minRowID: Int64
  public let contentHash: String?

  public init(
    inode: UInt64, lastRowID: Int64, minRowID: Int64, contentHash: String? = nil
  ) {
    self.inode = inode
    self.lastRowID = lastRowID
    self.minRowID = minRowID
    self.contentHash = contentHash
  }
}

public enum History {
  public static func read(oc: URL?, cc: URL?) throws -> [Event] {
    var events: [Event] = []
    if let oc {
      events.append(contentsOf: try readOpenCodex(oc))
    }
    if let cc {
      events.append(contentsOf: try readCCSwitch(cc))
    }
    events.sort { lhs, rhs in
      if lhs.time != rhs.time { return lhs.time < rhs.time }
      return lhs.id < rhs.id
    }
    return events
  }

  private enum ReadError: Error, LocalizedError {
    case sqlite(String)
    case missingTable
    case incompatibleSchema([String])
    case notAFile

    var errorDescription: String? {
      switch self {
      case .sqlite(let message):
        return "SQLite 读取失败: \(message)"
      case .missingTable:
        return "CC Switch 缺少 proxy_request_logs 表"
      case .incompatibleSchema(let missing):
        return "CC Switch proxy_request_logs 结构不兼容（缺少 \(missing.joined(separator: ", "))）"
      case .notAFile:
        return "CC Switch 路径不是文件"
      }
    }
  }

  private struct StagedEvent {
    var event: Event
    let base: String
    let content: String
  }

  private static func readOpenCodex(_ url: URL) throws -> [Event] {
    let status = pathStatus(url)
    guard status.exists, !status.isDirectory else { return [] }

    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    var staged: [StagedEvent] = []
    var lineStart = data.startIndex
    var index = data.startIndex

    func consume(_ range: Range<Data.Index>) {
      guard !range.isEmpty else { return }
      if let parsed = autoreleasepool(invoking: { parseOpenCodexLine(Data(data[range])) }) {
        staged.append(parsed)
      }
    }

    while index < data.endIndex {
      if data[index] == 0x0A {
        consume(lineStart..<index)
        lineStart = data.index(after: index)
      }
      index = data.index(after: index)
    }
    if lineStart < data.endIndex {
      consume(lineStart..<data.endIndex)
    }
    return assignIDs(prefix: "oc", rows: staged, priorCounts: [:])
  }

  private static func hashFileRange(file: FileHandle, upTo limitOffset: UInt64) throws -> SHA256 {
    var hasher = SHA256()
    guard limitOffset > 0 else { return hasher }
    try file.seek(toOffset: 0)
    // Reuse a single buffer. FileHandle's autoreleased chunks can otherwise
    // stay resident for the entire prefix verification on a worker thread.
    var buffer = [UInt8](repeating: 0, count: 128 * 1024)
    try buffer.withUnsafeMutableBytes { bytes in
      var left = limitOffset
      while left > 0 {
        try Task.checkCancellation()
        let count = Darwin.read(
          file.fileDescriptor, bytes.baseAddress, Int(min(UInt64(bytes.count), left)))
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { throw CocoaError(.fileReadUnknown) }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[..<count]))
        left -= UInt64(count)
      }
    }
    return hasher
  }

  private static func countOpenCodexPriorBases(
    file: FileHandle, upTo limitOffset: UInt64, targetBases: Set<String>
  ) throws -> [String: Int] {
    guard limitOffset > 0, !targetBases.isEmpty else { return [:] }
    try file.seek(toOffset: 0)
    var position: UInt64 = 0
    var partial = Data()
    var counts = [String: Int]()
    while position < limitOffset {
      let toRead = Int(min(limitOffset - position, 65536))
      guard let data = try autoreleasepool(invoking: { try file.read(upToCount: toRead) }), !data.isEmpty else { break }
      var start = data.startIndex
      for end in data.indices where data[end] == 10 {
        partial.append(data[start..<end])
        if let row = autoreleasepool(invoking: { parseOpenCodexLine(partial) }),
          targetBases.contains(row.base)
        {
          counts[row.base, default: 0] += 1
        }
        partial.removeAll(keepingCapacity: true)
        start = end + 1
      }
      partial.append(data[start...])
      position += UInt64(data.count)
    }
    return counts
  }

  public static func readOpenCodexIncremental(url: URL, cursor: OpenCodexCursor?) throws
    -> (events: [Event], cursor: OpenCodexCursor)
  {
    let batch = try readOpenCodexPage(url: url, cursor: cursor, limit: .max)
    return (batch.events, batch.cursor)
  }

  public static func readOpenCodexPage(url: URL, cursor: OpenCodexCursor?, limit: Int) throws
    -> (events: [Event], cursor: OpenCodexCursor, hasMore: Bool)
  {
    guard limit > 0 else { throw CocoaError(.fileReadUnknown) }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else {
      throw CocoaError(.fileReadUnknown)
    }
    let size = UInt64(info.st_size)
    let inode = UInt64(info.st_ino)
    // Verify a full streaming SHA-256 of bytes 0..<cursor.offset so any in-place
    // modification anywhere before the cursor resets to byte 0 with zero blind spots.
    var offset: UInt64 = 0
    var resumed = false
    var priorMaxTime: Double?
    var priorAtMax: [RecentIdentity]?
    var runningHasher = SHA256()
    if let cursor, cursor.inode == inode, size >= cursor.offset,
      let expectedHash = cursor.contentHash
    {
      let candidate = try hashFileRange(file: file, upTo: cursor.offset)
      let currentHash = Data(candidate.finalize()).base64EncodedString()
      if currentHash == expectedHash {
        offset = cursor.offset
        resumed = offset > 0
        priorMaxTime = cursor.maxTimestamp
        priorAtMax = cursor.atMaxTimestamp
        runningHasher = candidate
      }
    }
    let startOffset = offset
    try file.seek(toOffset: offset)
    var position = offset
    var partial = Data()
    var staged = [StagedEvent]()
    var hasMore = false
    let newlineByte = Data([0x0A])
    chunks: while position < size {
      guard let data = try autoreleasepool(invoking: { try file.read(upToCount: Int(min(size - position, 65536))) }),
        !data.isEmpty else { throw CocoaError(.fileReadUnknown) }
      var start = data.startIndex
      for end in data.indices where data[end] == 10 {
        partial.append(data[start..<end])
        runningHasher.update(data: partial)
        runningHasher.update(data: newlineByte)
        if let row = autoreleasepool(invoking: { parseOpenCodexLine(partial) }) {
          staged.append(row)
        }
        partial.removeAll(keepingCapacity: true)
        start = end + 1
        offset = position + UInt64(start)
        if staged.count == limit {
          hasMore = offset < size
          break chunks
        }
      }
      partial.append(data[start...])
      position += UInt64(data.count)
    }

    var priorCounts = [String: Int]()
    if resumed, !staged.isEmpty {
      let atMaxMap: [String: Int]? = priorAtMax.map {
        Dictionary($0.map { ($0.key, $0.count) }, uniquingKeysWith: max)
      }
      var needBackscan = Set<String>()
      for row in staged {
        let t = row.event.time.timeIntervalSince1970
        if let maxT = priorMaxTime {
          if t > maxT {
            continue
          } else if t == maxT, let atMaxMap {
            let key = stableID(prefix: "oc", base: row.base, ordinal: 0)
            if let count = atMaxMap[key] {
              priorCounts[row.base] = count
            }
          } else {
            needBackscan.insert(row.base)
          }
        } else {
          needBackscan.insert(row.base)
        }
      }
      if !needBackscan.isEmpty {
        let scanned = try countOpenCodexPriorBases(
          file: file, upTo: startOffset, targetBases: needBackscan)
        for (base, count) in scanned {
          priorCounts[base] = count
        }
      }
    }

    let events = assignIDs(prefix: "oc", rows: staged, priorCounts: priorCounts)

    var nextMaxTime = priorMaxTime
    var nextAtMaxMap: [String: Int]? = priorAtMax.map {
      Dictionary($0.map { ($0.key, $0.count) }, uniquingKeysWith: max)
    }
    if !resumed {
      nextMaxTime = nil
      nextAtMaxMap = [:]
    }
    for row in staged {
      let t = row.event.time.timeIntervalSince1970
      let key = stableID(prefix: "oc", base: row.base, ordinal: 0)
      if let cur = nextMaxTime {
        if t > cur {
          nextMaxTime = t
          nextAtMaxMap = [key: (priorCounts[row.base] ?? 0) + 1]
        } else if t == cur {
          if var map = nextAtMaxMap {
            map[key] = (map[key] ?? (priorCounts[row.base] ?? 0)) + 1
            nextAtMaxMap = map.count <= 64 ? map : nil
          }
        }
      } else {
        nextMaxTime = t
        nextAtMaxMap = [key: (priorCounts[row.base] ?? 0) + 1]
      }
    }

    let nextContentHash = Data(runningHasher.finalize()).base64EncodedString()
    var next = OpenCodexCursor(
      inode: inode, offset: offset, prefixHash: nextContentHash, size: size,
      contentHash: nextContentHash)
    next.maxTimestamp = nextMaxTime
    next.atMaxTimestamp = nextAtMaxMap.map { map in
      map.keys.sorted().map { RecentIdentity(key: $0, count: map[$0]!) }
    }
    return (events, next, hasMore)
  }

  private static func parseOpenCodexLine(_ line: Data) -> StagedEvent? {
    guard !line.isEmpty,
      let object = try? JSONSerialization.jsonObject(with: line, options: []),
      let entry = object as? [String: Any],
      let time = timestampDate(entry["timestamp"])
    else {
      return nil
    }

    let usage = entry["usage"] as? [String: Any] ?? [:]
    let inputNumber = numberValue(usage["inputTokens"])

    let cachedRaw: Any?
    if isPresent(usage["cachedInputTokens"]) {
      cachedRaw = usage["cachedInputTokens"]
    } else if isPresent(usage["cacheReadInputTokens"]) {
      cachedRaw = usage["cacheReadInputTokens"]
    } else if isPresent(usage["prompt_cache_hit_tokens"]) {
      cachedRaw = usage["prompt_cache_hit_tokens"]
    } else {
      cachedRaw = nil
    }

    var cachedNumber = numberValue(cachedRaw)
    let missNumber = numberValue(usage["prompt_cache_miss_tokens"])
    if cachedNumber == nil, let missNumber, let inputNumber {
      cachedNumber = max(0, inputNumber - missNumber)
    }

    let rawProvider = nonEmptyString(entry["provider"]) ?? "unknown"
    let model =
      nonEmptyString(entry["resolvedModel"])
      ?? nonEmptyString(entry["model"])
      ?? "-"
    let session =
      nonEmptyString(entry["sessionId"])
      ?? nonEmptyString(entry["session_id"])
      ?? nonEmptyString(entry["conversationId"])
      ?? nonEmptyString(entry["session"])
      ?? ""

    let cost = ["costUsd", "estimatedCostUsd", "cost"].lazy.flatMap { field in
      [numberValue(entry[field]), numberValue(usage[field])]
    }.compactMap { $0 }.first { $0 > 0 }
    // OpenCodex inputTokens is already the total input, including cached tokens.
    let event = Event(
      id: "",
      time: time,
      provider: canonicalProvider(rawProvider),
      model: model,
      session: session,
      input: integerValue(inputNumber) ?? 0,
      cached: integerValue(cachedNumber),
      output: integerValue(numberValue(usage["outputTokens"])) ?? 0,
      write: integerValue(numberValue(usage["cacheCreationInputTokens"])),
      reasoning: integerValue(numberValue(usage["reasoningOutputTokens"])),
      account: nil,
      duration: integerValue(numberValue(entry["durationMs"])),
      first: integerValue(numberValue(entry["firstOutputMs"])),
      status: integerValue(numberValue(entry["status"])),
      source: "oc",
      cost: cost,
      currency: cost == nil ? nil : "USD"
    )
    // Keep IDs compatible with imports made before source costs were retained.
    var identity = event
    identity.cost = nil
    identity.currency = nil
    let base = canonicalIdentity(for: identity)
    return StagedEvent(event: event, base: base, content: cost == nil ? base : canonicalIdentity(for: event))
  }

  private static func readCCSwitch(_ url: URL) throws -> [Event] {
    let status = pathStatus(url)
    guard status.exists else { return [] }
    guard !status.isDirectory else { throw ReadError.notAFile }

    return try readCCSwitchIncremental(url: url, cursor: nil).events
  }

  public static func readCCSwitchIncremental(url: URL, cursor: CCSwitchCursor?) throws
    -> (events: [Event], cursor: CCSwitchCursor)
  {
    let batch = try readCCSwitchPage(url: url, cursor: cursor, limit: .max)
    return (batch.events, batch.cursor)
  }

  public static func readCCSwitchPage(url: URL, cursor: CCSwitchCursor?, limit: Int) throws
    -> (events: [Event], cursor: CCSwitchCursor, hasMore: Bool)
  {
    guard limit > 0 else { throw CocoaError(.fileReadUnknown) }
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let inode = attrs[.systemFileNumber] as? UInt64 else { throw ReadError.notAFile }
    var optionalDatabase: OpaquePointer?
    let openResult = sqlite3_open_v2(url.path, &optionalDatabase, SQLITE_OPEN_READONLY, nil)
    guard openResult == SQLITE_OK, let database = optionalDatabase else {
      let message = optionalDatabase.map { sqliteMessage($0) } ?? "无法打开数据库"
      if let optionalDatabase { sqlite3_close(optionalDatabase) }
      throw ReadError.sqlite(message)
    }
    defer { sqlite3_close(database) }
    sqlite3_busy_timeout(database, 2_000)

    // Keep the bounds and rows in one snapshot. Separate scalar subqueries let
    // SQLite seek to both ends of the rowid tree without scanning the table.
    guard sqlite3_exec(database, "BEGIN", nil, nil, nil) == SQLITE_OK else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
    let columns = try validateCCSchema(database)
    var bounds: OpaquePointer?
    let rangeSQL = """
      SELECT (SELECT MIN(rowid) FROM proxy_request_logs),
             (SELECT MAX(rowid) FROM proxy_request_logs)
      """
    guard sqlite3_prepare_v2(database, rangeSQL, -1, &bounds, nil) == SQLITE_OK else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    defer { sqlite3_finalize(bounds) }
    guard sqlite3_step(bounds) == SQLITE_ROW else { throw ReadError.sqlite(sqliteMessage(database)) }
    let low = sqlite3_column_int64(bounds, 0)
    let high = sqlite3_column_int64(bounds, 1)
    if sqlite3_column_type(bounds, 0) == SQLITE_NULL {
      return ([], CCSwitchCursor(inode: inode, lastRowID: 0, minRowID: 0), false)
    }
    let hasRequestID = columns.contains("request_id")
    var after: Int64?
    var runningHasher = SHA256()
    if let cursor, cursor.inode == inode, cursor.minRowID == low, high >= cursor.lastRowID,
      let expectedHash = cursor.contentHash
    {
      var candidate = SHA256()
      try ccHashRows(
        database, after: nil, upTo: cursor.lastRowID, hasRequestID: hasRequestID, into: &candidate)
      let currentHash = Data(candidate.finalize()).base64EncodedString()
      if currentHash == expectedHash {
        if high == cursor.lastRowID { return ([], cursor, false) }
        after = cursor.lastRowID
        runningHasher = candidate
      }
    }
    let requestIDExpression = hasRequestID ? "request_id" : "NULL"
    let sql = """
      SELECT
          created_at,
          session_id,
          COALESCE(NULLIF(model, ''), NULLIF(request_model, ''), '-'),
          input_tokens,
          cache_read_tokens,
          cache_creation_tokens,
          output_tokens,
          latency_ms,
          first_token_ms,
          status_code,
          total_cost_usd,
          \(requestIDExpression), rowid
      FROM proxy_request_logs
      WHERE app_type = 'agy' \(after == nil ? "" : "AND rowid > ?")
      ORDER BY rowid ASC
      """

    var optionalStatement: OpaquePointer?
    let prepareResult = sqlite3_prepare_v2(database, sql, -1, &optionalStatement, nil)
    guard prepareResult == SQLITE_OK, let statement = optionalStatement else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    defer { sqlite3_finalize(statement) }
    if let after, sqlite3_bind_int64(statement, 1, after) != SQLITE_OK {
      throw ReadError.sqlite(sqliteMessage(database))
    }

    var staged: [StagedEvent] = []
    var stagedTimestamps: [Double] = []
    var stagedRequestIDs: [String?] = []
    var hasMore = false
    var nextLastRowID = high
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else {
        throw ReadError.sqlite(sqliteMessage(database))
      }
      guard let parsed = ccStagedEvent(from: statement) else { continue }
      staged.append(parsed.staged)
      stagedTimestamps.append(parsed.seconds)
      stagedRequestIDs.append(parsed.requestID)
      if staged.count == limit {
        let last = sqlite3_column_int64(statement, 12)
        nextLastRowID = last
        hasMore = last < high
        break
      }
    }
    let priorCounts: [String: Int]
    if let after, !staged.isEmpty {
      priorCounts = try ccPriorCounts(
        database, upToRowID: after, staged: staged,
        timestamps: stagedTimestamps, requestIDs: stagedRequestIDs,
        hasRequestID: hasRequestID)
    } else {
      priorCounts = [:]
    }
    try ccHashRows(
      database, after: after, upTo: nextLastRowID, hasRequestID: hasRequestID, into: &runningHasher)
    let nextContentHash = Data(runningHasher.finalize()).base64EncodedString()
    let next = CCSwitchCursor(
      inode: inode, lastRowID: nextLastRowID, minRowID: low, contentHash: nextContentHash)
    let events = assignIDs(prefix: "cc", rows: staged, priorCounts: priorCounts)
    return (events, next, hasMore)
  }

  private static func ccStagedEvent(from statement: OpaquePointer)
    -> (staged: StagedEvent, seconds: Double, requestID: String?)?
  {
    guard let seconds = sqliteDouble(statement, 0) else { return nil }
    let session = sqliteText(statement, 1) ?? ""
    let model = sqliteText(statement, 2) ?? "-"
    let uncached = sqliteInteger(statement, 3) ?? 0
    let cached = sqliteInteger(statement, 4) ?? 0
    let cacheWrite = sqliteInteger(statement, 5) ?? 0
    let output = sqliteInteger(statement, 6) ?? 0
    // CC Switch stores uncached input and cache reads in separate columns.
    let totalInput = saturatingAdd(saturatingAdd(uncached, cached), cacheWrite)
    let duration = sqliteInteger(statement, 7)
    let first = sqliteInteger(statement, 8)
    let status = sqliteInteger(statement, 9)
    let cost = sqliteDouble(statement, 10)
    let rawRequestID = sqliteText(statement, 11)
    let requestID = rawRequestID.flatMap { value in
      value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

    let event = Event(
      id: "",
      time: Date(timeIntervalSince1970: seconds),
      provider: "Antigravity",
      model: model,
      session: session,
      input: totalInput,
      cached: cached,
      output: output,
      write: cacheWrite,
      reasoning: nil,
      account: nil,
      duration: duration,
      first: first,
      status: status,
      source: "cc",
      cost: cost,
      currency: cost == nil ? nil : "USD"
    )
    let content = canonicalIdentity(for: event)
    let base = requestID.map { "request:\($0)" } ?? "content:\(content)"
    return (StagedEvent(event: event, base: base, content: content), seconds, requestID)
  }

  private static func ccHashRows(
    _ database: OpaquePointer, after: Int64?, upTo: Int64,
    hasRequestID: Bool, into hasher: inout SHA256
  ) throws {
    let requestIDExpression = hasRequestID ? "request_id" : "NULL"
    let sql = """
      SELECT
          rowid, app_type, created_at, session_id, model, request_model,
          input_tokens, cache_read_tokens, cache_creation_tokens,
          output_tokens, latency_ms, first_token_ms, status_code,
          total_cost_usd, \(requestIDExpression)
      FROM proxy_request_logs
      WHERE \(after == nil ? "" : "rowid > ? AND ")rowid <= ?
      ORDER BY rowid ASC
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    defer { sqlite3_finalize(stmt) }
    var bindIndex: Int32 = 1
    if let after {
      guard sqlite3_bind_int64(stmt, bindIndex, after) == SQLITE_OK else {
        throw ReadError.sqlite(sqliteMessage(database))
      }
      bindIndex += 1
    }
    guard sqlite3_bind_int64(stmt, bindIndex, upTo) == SQLITE_OK else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    var rowBytes = Data()
    rowBytes.reserveCapacity(256)
    while true {
      let step = sqlite3_step(stmt)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else { throw ReadError.sqlite(sqliteMessage(database)) }
      rowBytes.removeAll(keepingCapacity: true)
      for col: Int32 in 0..<15 {
        rowBytes.append(0x1F)
        switch sqlite3_column_type(stmt, col) {
        case SQLITE_NULL:
          rowBytes.append(0x4E)
        case SQLITE_INTEGER:
          rowBytes.append(0x49)
          var v = sqlite3_column_int64(stmt, col).littleEndian
          withUnsafeBytes(of: &v) { rowBytes.append(contentsOf: $0) }
        case SQLITE_FLOAT:
          rowBytes.append(0x46)
          var v = sqlite3_column_double(stmt, col).bitPattern.littleEndian
          withUnsafeBytes(of: &v) { rowBytes.append(contentsOf: $0) }
        case SQLITE_TEXT:
          rowBytes.append(0x54)
          let len = Int(sqlite3_column_bytes(stmt, col))
          var n = UInt64(len).littleEndian
          withUnsafeBytes(of: &n) { rowBytes.append(contentsOf: $0) }
          if len > 0, let ptr = sqlite3_column_text(stmt, col) {
            rowBytes.append(ptr, count: len)
          }
        case SQLITE_BLOB:
          rowBytes.append(0x42)
          let len = Int(sqlite3_column_bytes(stmt, col))
          var n = UInt64(len).littleEndian
          withUnsafeBytes(of: &n) { rowBytes.append(contentsOf: $0) }
          if len > 0, let ptr = sqlite3_column_blob(stmt, col) {
            rowBytes.append(ptr.assumingMemoryBound(to: UInt8.self), count: len)
          }
        default:
          rowBytes.append(0x3F)
        }
      }
      rowBytes.append(0x1E)
      hasher.update(data: rowBytes)
    }
  }

  private static func ccPriorCounts(
    _ database: OpaquePointer, upToRowID: Int64, staged: [StagedEvent],
    timestamps: [Double], requestIDs: [String?], hasRequestID: Bool
  ) throws -> [String: Int] {
    var counts = [String: Int]()
    let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    var uniqueReqIDs = Set<String>()
    var uniqueTimes = Set<Double>()
    var contentBases = Set<String>()
    for i in staged.indices {
      if let reqID = requestIDs[i] {
        uniqueReqIDs.insert(reqID)
      } else {
        uniqueTimes.insert(timestamps[i])
        contentBases.insert(staged[i].base)
      }
    }

    if hasRequestID, !uniqueReqIDs.isEmpty {
      let reqList = Array(uniqueReqIDs)
      for chunkStart in stride(from: 0, to: reqList.count, by: 400) {
        let chunk = Array(reqList[chunkStart..<min(chunkStart + 400, reqList.count)])
        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
        let sql = """
          SELECT request_id, created_at
          FROM proxy_request_logs
          WHERE app_type = 'agy' AND rowid <= ? AND request_id IN (\(placeholders))
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          throw ReadError.sqlite(sqliteMessage(database))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_int64(stmt, 1, upToRowID) == SQLITE_OK else {
          throw ReadError.sqlite(sqliteMessage(database))
        }
        for (idx, reqID) in chunk.enumerated() {
          guard sqlite3_bind_text(stmt, Int32(idx + 2), reqID, -1, sqliteTransient) == SQLITE_OK
          else {
            throw ReadError.sqlite(sqliteMessage(database))
          }
        }
        while true {
          let step = sqlite3_step(stmt)
          if step == SQLITE_DONE { break }
          guard step == SQLITE_ROW else { throw ReadError.sqlite(sqliteMessage(database)) }
          // Match ccStagedEvent exactly: skip rows with missing or non-numeric created_at.
          guard sqliteDouble(stmt, 1) != nil, let reqID = sqliteText(stmt, 0) else { continue }
          counts["request:\(reqID)", default: 0] += 1
        }
      }
    }

    if !uniqueTimes.isEmpty {
      let requestIDExpression = hasRequestID ? "request_id" : "NULL"
      let timeList = Array(uniqueTimes)
      for chunkStart in stride(from: 0, to: timeList.count, by: 400) {
        let chunk = Array(timeList[chunkStart..<min(chunkStart + 400, timeList.count)])
        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
        let sql = """
          SELECT
              created_at,
              session_id,
              COALESCE(NULLIF(model, ''), NULLIF(request_model, ''), '-'),
              input_tokens,
              cache_read_tokens,
              cache_creation_tokens,
              output_tokens,
              latency_ms,
              first_token_ms,
              status_code,
              total_cost_usd,
              \(requestIDExpression)
          FROM proxy_request_logs
          WHERE app_type = 'agy' AND rowid <= ? AND CAST(created_at AS REAL) IN (\(placeholders))
          """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
          throw ReadError.sqlite(sqliteMessage(database))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_int64(stmt, 1, upToRowID) == SQLITE_OK else {
          throw ReadError.sqlite(sqliteMessage(database))
        }
        for (idx, ts) in chunk.enumerated() {
          guard sqlite3_bind_double(stmt, Int32(idx + 2), ts) == SQLITE_OK else {
            throw ReadError.sqlite(sqliteMessage(database))
          }
        }
        while true {
          let step = sqlite3_step(stmt)
          if step == SQLITE_DONE { break }
          guard step == SQLITE_ROW else { throw ReadError.sqlite(sqliteMessage(database)) }
          guard let parsed = ccStagedEvent(from: stmt), parsed.requestID == nil,
            contentBases.contains(parsed.staged.base)
          else { continue }
          counts[parsed.staged.base, default: 0] += 1
        }
      }
    }

    return counts
  }

  private static func validateCCSchema(_ database: OpaquePointer) throws -> Set<String> {
    let tableSQL =
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'proxy_request_logs' LIMIT 1"
    var optionalTableStatement: OpaquePointer?
    let tablePrepare = sqlite3_prepare_v2(database, tableSQL, -1, &optionalTableStatement, nil)
    guard tablePrepare == SQLITE_OK, let tableStatement = optionalTableStatement else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    let tableStep = sqlite3_step(tableStatement)
    let tableError =
      tableStep == SQLITE_ROW || tableStep == SQLITE_DONE
      ? nil
      : sqliteMessage(database)
    sqlite3_finalize(tableStatement)
    if let tableError { throw ReadError.sqlite(tableError) }
    if tableStep == SQLITE_DONE { throw ReadError.missingTable }

    var optionalColumnStatement: OpaquePointer?
    let columnPrepare = sqlite3_prepare_v2(
      database,
      "PRAGMA table_info(proxy_request_logs)",
      -1,
      &optionalColumnStatement,
      nil
    )
    guard columnPrepare == SQLITE_OK, let columnStatement = optionalColumnStatement else {
      throw ReadError.sqlite(sqliteMessage(database))
    }
    defer { sqlite3_finalize(columnStatement) }

    var columns = Set<String>()
    while true {
      let step = sqlite3_step(columnStatement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else {
        throw ReadError.sqlite(sqliteMessage(database))
      }
      if let name = sqliteText(columnStatement, 1) {
        columns.insert(name)
      }
    }

    let required = [
      "app_type", "created_at", "model", "request_model",
      "input_tokens", "output_tokens", "cache_read_tokens",
      "cache_creation_tokens", "total_cost_usd", "latency_ms",
      "first_token_ms", "status_code", "session_id",
    ]
    let missing = required.filter { !columns.contains($0) }
    if !missing.isEmpty {
      throw ReadError.incompatibleSchema(missing)
    }
    return columns
  }

  private static func assignIDs(
    prefix: String, rows: [StagedEvent], priorCounts: [String: Int]
  ) -> [Event] {
    guard !rows.isEmpty else { return [] }
    // Assign collision ordinals strictly in source order so paged and full reads
    // attribute identical IDs to every event even when colliding bases differ in content.
    var events = rows.map(\.event)
    var seen = priorCounts
    for i in rows.indices {
      let base = rows[i].base
      let ordinal = seen[base, default: 0]
      seen[base] = ordinal + 1
      events[i].id = stableID(prefix: prefix, base: base, ordinal: ordinal)
    }
    return events
  }

  private static func canonicalIdentity(for event: Event) -> String {
    func field(_ value: String) -> String {
      "\(value.utf8.count):\(value)"
    }
    func optional(_ value: String?) -> String {
      guard let value else { return "n;" }
      return field(value)
    }
    func optional(_ value: Int?) -> String {
      value.map { "v\($0);" } ?? "n;"
    }
    func optional(_ value: Double?) -> String {
      value.map { "d\($0.bitPattern);" } ?? "n;"
    }

    let parts = [
      field(event.source),
      field(String(event.time.timeIntervalSince1970.bitPattern)),
      field(event.provider),
      field(event.model),
      field(event.session),
      field(String(event.input)),
      optional(event.cached),
      field(String(event.output)),
      optional(event.write),
      optional(event.reasoning),
      optional(event.account),
      optional(event.duration),
      optional(event.first),
      optional(event.status),
      optional(event.cost),
      optional(event.currency),
    ]
    return parts.joined(separator: "|")
  }

  private static func stableID(prefix: String, base: String, ordinal: Int) -> String {
    let payload = "\(prefix.utf8.count):\(prefix)|\(base.utf8.count):\(base)|\(ordinal)"
    let digest = SHA256.hash(data: Data(payload.utf8))
    let digits: [Character] = Array("0123456789abcdef")
    var hex = ""
    hex.reserveCapacity(64)
    for byte in digest {
      hex.append(digits[Int(byte >> 4)])
      hex.append(digits[Int(byte & 0x0F)])
    }
    return "\(prefix)-\(hex)"
  }

  private static func canonicalProvider(_ raw: String) -> String {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch normalized {
    case "openai", "codex":
      return "Codex"
    case "anthropic", "claude", "claude code":
      return "Claude Code"
    case "deepseek", "ds4":
      return "DeepSeek"
    case "antigravity", "agy", "google-antigravity":
      return "Antigravity"
    default:
      return "Other"
    }
  }

  private static func timestampDate(_ value: Any?) -> Date? {
    guard let value, !(value is NSNull) else { return nil }
    if let number = value as? NSNumber {
      guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
      let raw = number.doubleValue
      guard raw.isFinite else { return nil }
      let milliseconds = raw < 1_000_000_000_000 ? raw * 1_000 : raw
      guard milliseconds.isFinite else { return nil }
      return Date(timeIntervalSince1970: milliseconds / 1_000)
    }
    if let text = value as? String {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      let fractional = ISO8601DateFormatter()
      fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = fractional.date(from: trimmed) { return date }
      let plain = ISO8601DateFormatter()
      plain.formatOptions = [.withInternetDateTime]
      return plain.date(from: trimmed)
    }
    return nil
  }

  private static func numberValue(_ value: Any?) -> Double? {
    guard let value, !(value is NSNull) else { return nil }
    if let number = value as? NSNumber {
      guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
      let parsed = number.doubleValue
      return parsed.isFinite ? parsed : nil
    }
    if let text = value as? String {
      return parseNumberString(text)
    }
    return nil
  }

  private static func parseNumberString(_ text: String) -> Double? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let parsed = Double(trimmed), parsed.isFinite else { return nil }
    return parsed
  }

  private static func integerValue(_ value: Double?) -> Int? {
    guard let value, value.isFinite else { return nil }
    if value >= 9_223_372_036_854_775_808.0 { return .max }
    if value <= -9_223_372_036_854_775_808.0 { return .min }
    return Int(value)
  }

  private static func nonEmptyString(_ value: Any?) -> String? {
    guard let string = value as? String, !string.isEmpty else { return nil }
    return string
  }

  private static func isPresent(_ value: Any?) -> Bool {
    guard let value else { return false }
    return !(value is NSNull)
  }

  private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    if overflow { return rhs >= 0 ? .max : .min }
    return sum
  }

  private static func pathStatus(_ url: URL) -> (exists: Bool, isDirectory: Bool) {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    return (exists, isDirectory.boolValue)
  }

  private static func sqliteText(_ statement: OpaquePointer, _ column: Int32) -> String? {
    guard sqlite3_column_type(statement, column) != SQLITE_NULL,
      let text = sqlite3_column_text(statement, column)
    else {
      return nil
    }
    return String(cString: text)
  }

  private static func sqliteInteger(_ statement: OpaquePointer, _ column: Int32) -> Int? {
    switch sqlite3_column_type(statement, column) {
    case SQLITE_INTEGER:
      return Int(exactly: sqlite3_column_int64(statement, column))
    case SQLITE_FLOAT:
      return integerValue(sqlite3_column_double(statement, column))
    case SQLITE_TEXT:
      return sqliteText(statement, column)
        .flatMap(parseNumberString)
        .flatMap(integerValue)
    default:
      return nil
    }
  }

  private static func sqliteDouble(_ statement: OpaquePointer, _ column: Int32) -> Double? {
    switch sqlite3_column_type(statement, column) {
    case SQLITE_INTEGER:
      return Double(sqlite3_column_int64(statement, column))
    case SQLITE_FLOAT:
      let value = sqlite3_column_double(statement, column)
      return value.isFinite ? value : nil
    case SQLITE_TEXT:
      return sqliteText(statement, column).flatMap(parseNumberString)
    default:
      return nil
    }
  }

  private static func sqliteMessage(_ database: OpaquePointer) -> String {
    guard let message = sqlite3_errmsg(database) else { return "unknown error" }
    return String(cString: message)
  }
}
