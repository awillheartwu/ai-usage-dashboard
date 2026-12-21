import Foundation
import SQLite3

public enum AGYError: Error, LocalizedError, Equatable, Sendable {
  case unavailable(String)
  case busy
  case incompatible(String)

  public var errorDescription: String? {
    switch self {
    case .unavailable(let message):
      return message
    case .busy:
      return "AGY session database is busy"
    case .incompatible(let message):
      return message
    }
  }
}

public enum AGY {
  public static func read(_ url: URL, cursor: inout Cursor) throws -> [Event] {
    let path = url.isFileURL ? url.path(percentEncoded: false) : url.path
    guard !path.isEmpty else {
      throw AGYError.unavailable("AGY database path is empty")
    }
    guard FileManager.default.fileExists(atPath: path) else {
      throw AGYError.unavailable("AGY database does not exist at \(path)")
    }

    var strategy = initialReadStrategy(path: path)
    var busyAttempts = 0

    while true {
      do {
        let outcome = try attemptRead(path: path, strategy: strategy, cursor: cursor)
        cursor.offset = outcome.offset
        cursor.state = outcome.state
        return outcome.events
      } catch let failure as AGYReadFailure {
        switch failure {
        case .busy:
          busyAttempts += 1
          if busyAttempts >= 3 {
            throw AGYError.busy
          }
          Thread.sleep(forTimeInterval: 0.03)
        case .cantOpenWAL:
          switch strategy {
          case .readOnly:
            let hasWAL = FileManager.default.fileExists(atPath: path + "-wal")
            strategy = hasWAL ? .snapshot : .immutable
          case .immutable, .snapshot:
            throw AGYError.unavailable("Unable to read AGY database at \(path)")
          }
        case .incompatible(let message):
          throw AGYError.incompatible(message)
        case .unavailable(let message):
          throw AGYError.unavailable(message)
        }
      }
    }
  }
}

private enum AGYOpenStrategy {
  case readOnly
  case immutable
  case snapshot
}

private enum AGYReadFailure: Error {
  case busy
  case cantOpenWAL
  case incompatible(String)
  case unavailable(String)
}

private struct AGYReadOutcome {
  let events: [Event]
  let offset: Int64
  let state: String
}

private struct AGYCursorState: Codable {
  var version: Int
  var identity: String?
  var pending: [Int64]
}

private struct AGYStepRow {
  let idx: Int64
  let status: Int64
  let metadata: Data?
}

private struct AGYStepMetadata {
  let seconds: Int64
  let nanos: Int64
  let generationIndex: Int64
  let sourceSession: String
}

private struct AGYGenerationMetadata {
  let uncachedInput: Int
  let cacheRead: Int
  let cacheWrite: Int
  let output: Int
  let firstMilliseconds: Int?
  let streamingMilliseconds: Int?
  let modelName: String?
  let modelID: String?
}

private final class AGYDatabaseHandle {
  let db: OpaquePointer
  let temporaryDirectory: URL?

  init(db: OpaquePointer, temporaryDirectory: URL? = nil) {
    self.db = db
    self.temporaryDirectory = temporaryDirectory
  }

  func close() {
    sqlite3_close_v2(db)
    if let temporaryDirectory {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }
  }
}

extension AGY {
  fileprivate static func initialReadStrategy(path: String) -> AGYOpenStrategy {
    guard isWALDatabase(path: path) else {
      return .readOnly
    }
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: path + "-shm") {
      return .readOnly
    }
    if fileManager.fileExists(atPath: path + "-wal") {
      return .snapshot
    }
    return .immutable
  }

  fileprivate static func isWALDatabase(path: String) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
      return false
    }
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: 100), header.count >= 20 else {
      return false
    }
    let bytes = Array(header.prefix(20))
    return bytes[18] == 2 || bytes[19] == 2
  }

  fileprivate static func attemptRead(path: String, strategy: AGYOpenStrategy, cursor: Cursor)
    throws -> AGYReadOutcome
  {
    let handle = try openDatabase(path: path, strategy: strategy)
    defer { handle.close() }
    return try readDatabase(db: handle.db, path: path, cursor: cursor)
  }

  fileprivate static func openDatabase(path: String, strategy: AGYOpenStrategy) throws
    -> AGYDatabaseHandle
  {
    switch strategy {
    case .readOnly:
      return try openSQLite(
        name: path, flags: SQLITE_OPEN_READONLY, context: "Unable to open AGY database")
    case .immutable:
      let uri = fileURI(path: path, query: "mode=ro&immutable=1")
      return try openSQLite(
        name: uri,
        flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
        context: "Unable to open AGY database read-only"
      )
    case .snapshot:
      return try makeTemporarySnapshot(path: path)
    }
  }

  fileprivate static func openSQLite(name: String, flags: Int32, context: String) throws
    -> AGYDatabaseHandle
  {
    var database: OpaquePointer?
    let result = sqlite3_open_v2(name, &database, flags, nil)
    guard result == SQLITE_OK, let database else {
      let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(result)"
      if let database {
        sqlite3_close_v2(database)
      }
      if (result & 0xFF) == SQLITE_BUSY || (result & 0xFF) == SQLITE_LOCKED {
        throw AGYReadFailure.busy
      }
      throw AGYReadFailure.unavailable("\(context): \(message)")
    }

    sqlite3_busy_timeout(database, 200)
    let pragma = sqlite3_exec(database, "PRAGMA query_only=ON", nil, nil, nil)
    guard pragma == SQLITE_OK else {
      let failure = mapSQLiteFailure(database: database, code: pragma, context: context)
      sqlite3_close_v2(database)
      throw failure
    }
    return AGYDatabaseHandle(db: database)
  }

  fileprivate static func makeTemporarySnapshot(path: String) throws -> AGYDatabaseHandle {
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory
      .appendingPathComponent("usage-agy-\(UUID().uuidString)", isDirectory: true)
    do {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      throw AGYReadFailure.unavailable("Unable to create AGY snapshot directory: \(error)")
    }

    let snapshotPath = directory.appendingPathComponent("snapshot.db").path
    do {
      try fileManager.copyItem(atPath: path, toPath: snapshotPath)
      try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotPath)
      let walPath = path + "-wal"
      if fileManager.fileExists(atPath: walPath) {
        try fileManager.copyItem(atPath: walPath, toPath: snapshotPath + "-wal")
        try? fileManager.setAttributes(
          [.posixPermissions: 0o600],
          ofItemAtPath: snapshotPath + "-wal"
        )
      }
    } catch {
      try? fileManager.removeItem(at: directory)
      throw AGYReadFailure.unavailable("Unable to snapshot AGY database: \(error)")
    }

    do {
      let handle = try openSQLite(
        name: snapshotPath,
        flags: SQLITE_OPEN_READWRITE,
        context: "Unable to open AGY snapshot"
      )
      return AGYDatabaseHandle(db: handle.db, temporaryDirectory: directory)
    } catch {
      try? fileManager.removeItem(at: directory)
      throw error
    }
  }

  fileprivate static func fileURI(path: String, query: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "?#")
    let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    return "file:\(encoded)?\(query)"
  }

  fileprivate static func mapSQLiteFailure(database: OpaquePointer?, code: Int32, context: String)
    -> AGYReadFailure
  {
    let primary = code & 0xFF
    let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code)"
    if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
      return .busy
    }
    if primary == SQLITE_CANTOPEN {
      return .cantOpenWAL
    }
    if primary == SQLITE_ERROR || primary == SQLITE_NOTADB || primary == SQLITE_CORRUPT {
      return .incompatible("\(context): \(message)")
    }
    return .unavailable("\(context): \(message)")
  }

  fileprivate static func execute(_ sql: String, on database: OpaquePointer, context: String) throws
  {
    let result = sqlite3_exec(database, sql, nil, nil, nil)
    guard result == SQLITE_OK else {
      throw mapSQLiteFailure(database: database, code: result, context: context)
    }
  }

  fileprivate static func preparedStatement(_ sql: String, database: OpaquePointer) throws
    -> OpaquePointer
  {
    var statement: OpaquePointer?
    let result = sql.withCString { sqlite3_prepare_v2(database, $0, -1, &statement, nil) }
    guard result == SQLITE_OK, let statement else {
      if let statement {
        sqlite3_finalize(statement)
      }
      throw mapSQLiteFailure(
        database: database, code: result, context: "Unable to query AGY session database")
    }
    return statement
  }

  fileprivate static func readDatabase(db: OpaquePointer, path: String, cursor: Cursor) throws
    -> AGYReadOutcome
  {
    try execute("BEGIN DEFERRED", on: db, context: "Unable to begin AGY read transaction")
    var committed = false
    defer {
      if !committed {
        _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
      }
    }

    let identity = fileIdentity(path: path)
    let decodedState = decodeCursorState(cursor.state)
    var offset = cursor.offset
    var pending = Array((decodedState?.pending ?? []).suffix(256))

    if let savedIdentity = decodedState?.identity, savedIdentity != identity {
      offset = 0
      pending = []
    }

    let maxIndex = try maxGenerationStepIndex(database: db)
    if maxIndex < offset {
      offset = 0
      pending = []
    }

    let pendingRows = try fetchSteps(database: db, indices: pending)
    let newRows = try fetchSteps(database: db, after: offset)
    var rowsByIndex: [Int64: AGYStepRow] = [:]
    for row in pendingRows {
      rowsByIndex[row.idx] = row
    }
    for row in newRows {
      rowsByIndex[row.idx] = row
    }
    let rows = rowsByIndex.values.sorted { $0.idx < $1.idx }

    let fallbackSession = conversationIdentifier(path: path)
    var nextPending = Set<Int64>()
    var events: [Event] = []
    var emittedIDs = Set<String>()
    var maxScanned = offset

    for row in rows {
      if row.idx > maxScanned {
        maxScanned = row.idx
      }
      if isPendingStatus(row.status) {
        nextPending.insert(row.idx)
        continue
      }
      guard let metadata = row.metadata, !metadata.isEmpty else {
        nextPending.insert(row.idx)
        continue
      }

      let step: AGYStepMetadata
      do {
        step = try metadata.withUnsafeBytes { bytes in
          try parseStepMetadata(bytes)
        }
      } catch {
        throw AGYReadFailure.incompatible(
          "AGY step metadata is incompatible at step \(row.idx): \(describe(error))"
        )
      }

      let generation: AGYGenerationMetadata?
      do {
        generation = try fetchGeneration(database: db, index: step.generationIndex)
      } catch let failure as AGYReadFailure {
        throw failure
      } catch {
        throw AGYReadFailure.incompatible(
          "AGY generation metadata is incompatible at step \(row.idx) "
            + "(generation \(step.generationIndex)): \(describe(error))"
        )
      }

      guard let generation else {
        nextPending.insert(row.idx)
        continue
      }

      let sourceSession = step.sourceSession.trimmingCharacters(in: .whitespacesAndNewlines)
      let session = sourceSession.isEmpty ? fallbackSession : sourceSession
      let id = "agy:\(session):\(step.generationIndex)"
      guard emittedIDs.insert(id).inserted else {
        continue
      }
      events.append(makeEvent(id: id, session: session, step: step, generation: generation))
    }

    try execute("COMMIT", on: db, context: "Unable to finish AGY read transaction")
    committed = true

    let state = AGYCursorState(
      version: 1,
      identity: identity,
      pending: Array(nextPending.sorted().suffix(256))
    )
    return AGYReadOutcome(
      events: events,
      offset: max(offset, maxScanned),
      state: encodeCursorState(state)
    )
  }

  fileprivate static func maxGenerationStepIndex(database: OpaquePointer) throws -> Int64 {
    let statement = try preparedStatement(
      "SELECT COALESCE(MAX(idx), 0) FROM steps WHERE step_type = 15",
      database: database
    )
    defer { sqlite3_finalize(statement) }
    let result = sqlite3_step(statement)
    guard result == SQLITE_ROW else {
      throw mapSQLiteFailure(
        database: database, code: result, context: "Unable to inspect AGY steps")
    }
    return sqlite3_column_int64(statement, 0)
  }

  fileprivate static func fetchSteps(database: OpaquePointer, after offset: Int64) throws
    -> [AGYStepRow]
  {
    let statement = try preparedStatement(
      "SELECT idx, status, metadata FROM steps WHERE step_type = 15 AND idx > ?1 ORDER BY idx ASC",
      database: database
    )
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, offset)

    var rows: [AGYStepRow] = []
    while true {
      let result = sqlite3_step(statement)
      if result == SQLITE_DONE {
        break
      }
      guard result == SQLITE_ROW else {
        throw mapSQLiteFailure(
          database: database, code: result, context: "Unable to read AGY steps")
      }
      rows.append(readStepRow(statement))
    }
    return rows
  }

  fileprivate static func fetchSteps(database: OpaquePointer, indices: [Int64]) throws
    -> [AGYStepRow]
  {
    guard !indices.isEmpty else {
      return []
    }
    let statement = try preparedStatement(
      "SELECT idx, status, metadata FROM steps WHERE idx = ?1 AND step_type = 15 LIMIT 1",
      database: database
    )
    defer { sqlite3_finalize(statement) }

    var rows: [AGYStepRow] = []
    for index in Set(indices) {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
      sqlite3_bind_int64(statement, 1, index)
      let result = sqlite3_step(statement)
      if result == SQLITE_DONE {
        continue
      }
      guard result == SQLITE_ROW else {
        throw mapSQLiteFailure(
          database: database, code: result, context: "Unable to re-read AGY steps")
      }
      rows.append(readStepRow(statement))
    }
    return rows
  }

  fileprivate static func readStepRow(_ statement: OpaquePointer) -> AGYStepRow {
    let idx = sqlite3_column_int64(statement, 0)
    let status = sqlite3_column_int64(statement, 1)
    var metadata: Data?
    if sqlite3_column_type(statement, 2) != SQLITE_NULL {
      let bytes = sqlite3_column_blob(statement, 2)
      let count = Int(sqlite3_column_bytes(statement, 2))
      if count > 0, let bytes {
        metadata = Data(bytes: bytes, count: count)
      } else {
        metadata = Data()
      }
    }
    return AGYStepRow(idx: idx, status: status, metadata: metadata)
  }

  fileprivate static func fetchGeneration(database: OpaquePointer, index: Int64) throws
    -> AGYGenerationMetadata?
  {
    let statement = try preparedStatement(
      "SELECT data FROM gen_metadata WHERE idx = ?1 LIMIT 1",
      database: database
    )
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, index)

    let result = sqlite3_step(statement)
    if result == SQLITE_DONE {
      return nil
    }
    guard result == SQLITE_ROW else {
      throw mapSQLiteFailure(
        database: database, code: result, context: "Unable to read AGY generation metadata")
    }
    guard sqlite3_column_type(statement, 0) != SQLITE_NULL else {
      return nil
    }
    let bytes = sqlite3_column_blob(statement, 0)
    let count = Int(sqlite3_column_bytes(statement, 0))
    guard count > 0, let bytes else {
      return nil
    }
    return try parseGenerationMetadata(UnsafeRawBufferPointer(start: bytes, count: count))
  }

  fileprivate static func isPendingStatus(_ status: Int64) -> Bool {
    switch status {
    case 1, 2, 8, 9, 11:
      return true
    default:
      return false
    }
  }

  fileprivate static func makeEvent(
    id: String,
    session: String,
    step: AGYStepMetadata,
    generation: AGYGenerationMetadata
  ) -> Event {
    let input = saturatingSum(generation.uncachedInput, generation.cacheRead, generation.cacheWrite)
    var duration: Int?
    if let first = generation.firstMilliseconds, let streaming = generation.streamingMilliseconds {
      let (total, overflow) = first.addingReportingOverflow(streaming)
      duration = overflow ? Int.max : total
    }

    let model = selectedModel(modelName: generation.modelName, modelID: generation.modelID)
    let time = Date(
      timeIntervalSince1970: TimeInterval(step.seconds) + TimeInterval(step.nanos) / 1_000_000_000
    )

    return Event(
      id: id,
      time: time,
      provider: "Antigravity",
      model: model,
      session: session,
      input: input,
      cached: generation.cacheRead,
      output: generation.output,
      write: generation.cacheWrite > 0 ? generation.cacheWrite : nil,
      reasoning: nil,
      account: nil,
      duration: duration,
      first: generation.firstMilliseconds,
      status: nil,
      source: "native",
      cost: nil,
      currency: nil
    )
  }

  fileprivate static func saturatingSum(_ values: Int...) -> Int {
    var total = 0
    for value in values {
      let (sum, overflow) = total.addingReportingOverflow(max(0, value))
      if overflow {
        return Int.max
      }
      total = sum
    }
    return total
  }

  fileprivate static func nonEmpty(_ value: String?) -> String? {
    guard let value else {
      return nil
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  fileprivate static func selectedModel(modelName: String?, modelID: String?) -> String {
    let name = nonEmpty(modelName)
    let identifier = nonEmpty(modelID)
    if let identifier, isCanonicalModelIdentifier(identifier) {
      return identifier
    }
    return name ?? identifier ?? "-"
  }

  fileprivate static func isCanonicalModelIdentifier(_ value: String) -> Bool {
    guard value.contains("-") else {
      return false
    }
    var hasLowercaseLetter = false
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 97...122:
        hasLowercaseLetter = true
      case 48...57, 45, 46:
        continue
      default:
        return false
      }
    }
    return hasLowercaseLetter
  }

  fileprivate static func fileIdentity(path: String) -> String {
    if let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      let number = attributes[.systemFileNumber] as? NSNumber,
      number.int64Value > 0
    {
      return "inode:\(number.int64Value)"
    }
    return "file:\(conversationIdentifier(path: path))"
  }

  fileprivate static func conversationIdentifier(path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    if name.lowercased().hasSuffix(".db") {
      return String(name.dropLast(3))
    }
    return name
  }

  fileprivate static func decodeCursorState(_ state: String) -> AGYCursorState? {
    guard !state.isEmpty, let data = state.data(using: .utf8) else {
      return nil
    }
    guard let decoded = try? JSONDecoder().decode(AGYCursorState.self, from: data),
      decoded.version == 1
    else {
      return nil
    }
    return decoded
  }

  fileprivate static func encodeCursorState(_ state: AGYCursorState) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(state) else {
      return ""
    }
    return String(decoding: data, as: UTF8.self)
  }

  fileprivate static func describe(_ error: Error) -> String {
    if let parseError = error as? AGYParseError {
      return parseError.description
    }
    return String(describing: error)
  }
}

private enum AGYParseError: Error, CustomStringConvertible {
  case truncated
  case invalidVarint
  case invalidTag
  case invalidWireType(Int)
  case wireTypeMismatch(field: Int, wire: UInt64)
  case invalidGroup
  case missingField(Int, context: String)
  case invalidUTF8
  case invalidIndex

  var description: String {
    switch self {
    case .truncated:
      return "truncated protobuf data"
    case .invalidVarint:
      return "invalid protobuf varint"
    case .invalidTag:
      return "invalid protobuf tag"
    case .invalidWireType(let wire):
      return "invalid protobuf wire type \(wire)"
    case .wireTypeMismatch(let field, let wire):
      return "unexpected wire type \(wire) for field \(field)"
    case .invalidGroup:
      return "unbalanced protobuf group"
    case .missingField(let field, let context):
      return "missing protobuf field \(field) in \(context)"
    case .invalidUTF8:
      return "invalid UTF-8 string in protobuf"
    case .invalidIndex:
      return "invalid generation index"
    }
  }
}

private struct AGYTag {
  let number: Int
  let wire: UInt64
}

private struct AGYProtobufReader {
  let base: UnsafeRawBufferPointer
  var position: Int
  let limit: Int

  init(_ base: UnsafeRawBufferPointer) {
    self.base = base
    self.position = 0
    self.limit = base.count
  }

  init(base: UnsafeRawBufferPointer, start: Int, end: Int) {
    self.base = base
    self.position = start
    self.limit = end
  }

  func subreader(_ range: Range<Int>) -> AGYProtobufReader {
    AGYProtobufReader(base: base, start: range.lowerBound, end: range.upperBound)
  }

  mutating func nextTag() throws -> AGYTag? {
    guard position < limit else {
      return nil
    }
    let key = try readVarint()
    let number = Int(key >> 3)
    let wire = key & 7
    guard number > 0, number <= 536_870_911 else {
      throw AGYParseError.invalidTag
    }
    return AGYTag(number: number, wire: wire)
  }

  mutating func readVarint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    for _ in 0..<10 {
      guard position < limit else {
        throw AGYParseError.truncated
      }
      let byte = UInt64(base[position])
      position += 1
      if shift == 63 && byte > 1 {
        throw AGYParseError.invalidVarint
      }
      result |= (byte & 0x7F) << shift
      if byte & 0x80 == 0 {
        return result
      }
      shift += 7
    }
    throw AGYParseError.invalidVarint
  }

  mutating func readLengthDelimitedRange() throws -> Range<Int> {
    let length = try readVarint()
    guard length <= UInt64(limit - position) else {
      throw AGYParseError.truncated
    }
    let count = Int(length)
    let range = position..<(position + count)
    position += count
    return range
  }

  mutating func readString() throws -> String {
    let range = try readLengthDelimitedRange()
    if range.isEmpty {
      return ""
    }
    guard let address = base.baseAddress else {
      throw AGYParseError.truncated
    }
    let data = Data(bytes: address.advanced(by: range.lowerBound), count: range.count)
    guard let value = String(data: data, encoding: .utf8) else {
      throw AGYParseError.invalidUTF8
    }
    return value
  }

  mutating func skip(wire: UInt64, fieldNumber: Int) throws {
    switch wire {
    case 0:
      _ = try readVarint()
    case 1:
      guard limit - position >= 8 else {
        throw AGYParseError.truncated
      }
      position += 8
    case 2:
      _ = try readLengthDelimitedRange()
    case 3:
      while let tag = try nextTag() {
        if tag.wire == 4 {
          guard tag.number == fieldNumber else {
            throw AGYParseError.invalidGroup
          }
          return
        }
        try skip(wire: tag.wire, fieldNumber: tag.number)
      }
      throw AGYParseError.truncated
    case 4:
      throw AGYParseError.invalidGroup
    case 5:
      guard limit - position >= 4 else {
        throw AGYParseError.truncated
      }
      position += 4
    default:
      throw AGYParseError.invalidWireType(Int(wire))
    }
  }
}

extension AGY {
  fileprivate static func parseStepMetadata(_ bytes: UnsafeRawBufferPointer) throws
    -> AGYStepMetadata
  {
    var reader = AGYProtobufReader(bytes)
    var timestampRange: Range<Int>?
    var generationRange: Range<Int>?

    while let tag = try reader.nextTag() {
      switch tag.number {
      case 1:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 1, wire: tag.wire)
        }
        timestampRange = try reader.readLengthDelimitedRange()
      case 20:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 20, wire: tag.wire)
        }
        generationRange = try reader.readLengthDelimitedRange()
      default:
        try reader.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    guard let timestampRange else {
      throw AGYParseError.missingField(1, context: "step metadata")
    }
    guard let generationRange else {
      throw AGYParseError.missingField(20, context: "step metadata")
    }

    var seconds: Int64 = 0
    var nanos: Int64 = 0
    var timestamp = reader.subreader(timestampRange)
    while let tag = try timestamp.nextTag() {
      switch (tag.number, tag.wire) {
      case (1, 0):
        seconds = Int64(bitPattern: try timestamp.readVarint())
      case (2, 0):
        nanos = Int64(bitPattern: try timestamp.readVarint())
      default:
        try timestamp.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    var generationIndex: Int64 = 0
    var sourceSession = ""
    var reference = reader.subreader(generationRange)
    while let tag = try reference.nextTag() {
      switch (tag.number, tag.wire) {
      case (3, 0):
        generationIndex = Int64(bitPattern: try reference.readVarint())
      case (4, 2):
        sourceSession = try reference.readString()
      default:
        try reference.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }
    guard generationIndex >= 0 else {
      throw AGYParseError.invalidIndex
    }

    return AGYStepMetadata(
      seconds: seconds,
      nanos: nanos,
      generationIndex: generationIndex,
      sourceSession: sourceSession
    )
  }

  fileprivate static func parseGenerationMetadata(_ bytes: UnsafeRawBufferPointer) throws
    -> AGYGenerationMetadata
  {
    var reader = AGYProtobufReader(bytes)
    var generationRange: Range<Int>?

    while let tag = try reader.nextTag() {
      switch tag.number {
      case 1:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 1, wire: tag.wire)
        }
        generationRange = try reader.readLengthDelimitedRange()
      default:
        try reader.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    guard let generationRange else {
      throw AGYParseError.missingField(1, context: "generation metadata")
    }

    var usageRange: Range<Int>?
    var firstRange: Range<Int>?
    var streamingRange: Range<Int>?
    var modelName: String?
    var modelID: String?

    var generation = reader.subreader(generationRange)
    while let tag = try generation.nextTag() {
      switch tag.number {
      case 4:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 4, wire: tag.wire)
        }
        usageRange = try generation.readLengthDelimitedRange()
      case 11:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 11, wire: tag.wire)
        }
        firstRange = try generation.readLengthDelimitedRange()
      case 12:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 12, wire: tag.wire)
        }
        streamingRange = try generation.readLengthDelimitedRange()
      case 19:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 19, wire: tag.wire)
        }
        modelName = try generation.readString()
      case 21:
        guard tag.wire == 2 else {
          throw AGYParseError.wireTypeMismatch(field: 21, wire: tag.wire)
        }
        modelID = try generation.readString()
      default:
        try generation.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    guard let usageRange else {
      throw AGYParseError.missingField(4, context: "generation metadata")
    }

    var uncachedInput = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0
    var usage = generation.subreader(usageRange)
    while let tag = try usage.nextTag() {
      switch (tag.number, tag.wire) {
      case (2, 0):
        uncachedInput = tokenCount(try usage.readVarint())
      case (3, 0):
        output = tokenCount(try usage.readVarint())
      case (4, 0):
        cacheWrite = tokenCount(try usage.readVarint())
      case (5, 0):
        cacheRead = tokenCount(try usage.readVarint())
      default:
        try usage.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    let firstMilliseconds =
      try firstRange.map {
        try parseDurationMilliseconds($0, reader: generation)
      } ?? nil
    let streamingMilliseconds =
      try streamingRange.map {
        try parseDurationMilliseconds($0, reader: generation)
      } ?? nil

    return AGYGenerationMetadata(
      uncachedInput: uncachedInput,
      cacheRead: cacheRead,
      cacheWrite: cacheWrite,
      output: output,
      firstMilliseconds: firstMilliseconds,
      streamingMilliseconds: streamingMilliseconds,
      modelName: modelName,
      modelID: modelID
    )
  }

  fileprivate static func parseDurationMilliseconds(
    _ range: Range<Int>,
    reader: AGYProtobufReader
  ) throws -> Int? {
    var duration = reader.subreader(range)
    var seconds: Int64 = 0
    var nanos: Int64 = 0

    while let tag = try duration.nextTag() {
      switch (tag.number, tag.wire) {
      case (1, 0):
        seconds = Int64(bitPattern: try duration.readVarint())
      case (2, 0):
        nanos = Int64(bitPattern: try duration.readVarint())
      default:
        try duration.skip(wire: tag.wire, fieldNumber: tag.number)
      }
    }

    guard seconds >= 0, nanos >= 0 else {
      return nil
    }
    let (secondsInMilliseconds, multiplyOverflow) = seconds.multipliedReportingOverflow(by: 1000)
    guard !multiplyOverflow else {
      return nil
    }
    let (milliseconds, addOverflow) = secondsInMilliseconds.addingReportingOverflow(
      nanos / 1_000_000)
    guard !addOverflow, milliseconds >= 0 else {
      return nil
    }
    return Int(clamping: milliseconds)
  }

  fileprivate static func tokenCount(_ value: UInt64) -> Int {
    Int(clamping: value)
  }
}
