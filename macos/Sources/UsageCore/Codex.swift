import CoreFoundation
import CryptoKit
import Foundation

enum Codex {
  static func read(_ url: URL, cursor: inout Cursor) throws -> [Event] {
    try readDetailed(url, cursor: &cursor).events
  }

  struct ReadResult {
    var coldStart = false
    var events: [Event] = []
    var timingHints: [CodexTimingHint] = []
    var legacyAliases: [String: String] = [:]
  }

  static func readDetailed(_ url: URL, cursor: inout Cursor) throws -> ReadResult {
    let snapshot = try fileSnapshot(for: url)
    let timestamps = TimestampParser()
    let fallbackSession = url.deletingPathExtension().lastPathComponent

    var state = decodeState(cursor.state) ?? ScanState()
    if state.version != ScanState.currentVersion {
      let recent = state.recent
      state = ScanState()
      state.recent = recent
    }

    var startOffset: Int64 = 0
    var emitCutoff: Int64 = 0

    if cursor.offset > 0 {
      let offset = cursor.offset
      if offset > snapshot.size {
        resetScanState(&state)
      } else if cursor.state.isEmpty && state.fileID.isEmpty && state.session == nil {
        if try isLineBoundary(url: url, offset: offset) {
          startOffset = 0
          emitCutoff = offset
        }
      } else if state.fileID == snapshot.fileID {
        let hashes = try prefixAndBoundaryHashes(url: url, offset: offset)
        if hashes.prefix == state.prefixHash && hashes.boundary == state.boundaryHash {
          if offset == snapshot.size && snapshot.modifiedMicros == state.modifiedMicros {
            return ReadResult()
          }
          startOffset = offset
        } else {
          if hasMatchingPrefix(
            url: url,
            offset: offset,
            fileSize: snapshot.size,
            prefixHash: state.prefixHash,
            boundaryHash: state.boundaryHash
          ) {
            emitCutoff = offset
          }
          resetScanState(&state)
        }
      } else {
        if hasMatchingPrefix(
          url: url,
          offset: offset,
          fileSize: snapshot.size,
          prefixHash: state.prefixHash,
          boundaryHash: state.boundaryHash
        ) {
          emitCutoff = offset
        }
        resetScanState(&state)
      }
    } else if !state.fileID.isEmpty && state.fileID != snapshot.fileID {
      resetScanState(&state)
    }

    var scanner = Scanner(
      fallbackSession: fallbackSession,
      timestamps: timestamps,
      state: state,
      emitCutoff: emitCutoff
    )

    let consumedOffset = try scan(
      url: url,
      from: startOffset,
      scanner: &scanner
    )

    scanner.state.version = ScanState.currentVersion
    scanner.state.fileID = snapshot.fileID
    scanner.state.modifiedMicros = snapshot.modifiedMicros
    let finalHashes = try prefixAndBoundaryHashes(url: url, offset: consumedOffset)
    scanner.state.prefixHash = finalHashes.prefix
    scanner.state.boundaryHash = finalHashes.boundary

    cursor.offset = consumedOffset
    let encoder = JSONEncoder()
    if let encoded = try? encoder.encode(scanner.state) {
      cursor.state = String(decoding: encoded, as: UTF8.self)
    } else {
      cursor.state = ""
    }
    return ReadResult(coldStart: startOffset == 0, events: scanner.events,
      timingHints: scanner.timingHints, legacyAliases: scanner.legacyAliases)
  }

  private static let recentIDLimit = 512
  private static let prefixLength: Int64 = 256
  private static let boundaryLength: Int64 = 64
  private static let chunkSize = 64 * 1024
  private static let relevantMarkers = [
    Data("session_meta".utf8),
    Data("turn_context".utf8),
    Data("token_count".utf8),
    Data("token_usage_record".utf8),
    Data("task_started".utf8),
    Data("item_completed".utf8),
    Data("response_item".utf8),
  ]

  private enum ReadFailure: Error {
    case notRegularFile
  }

  private struct FileSnapshot {
    let size: Int64
    let fileID: String
    let modifiedMicros: Int64
  }

  private struct TokenUsage: Codable, Equatable {
    var input: Int64?
    var uncached: Int64?
    var cached: Int64?
    var cacheWrite: Int64?
    var output: Int64?
    var reasoning: Int64?
    var total: Int64?

    var measured: Bool {
      let values = [input, uncached, cached, cacheWrite, output, reasoning]
      return values.contains { value in
        guard let value else { return false }
        return value > 0
      }
    }

    var canonical: String {
      let values = [input, uncached, cached, cacheWrite, output, reasoning, total]
      return values.map { $0.map(String.init) ?? "n" }.joined(separator: ",")
    }
  }

  private struct ScanState: Codable {
    static let currentVersion = 1

    var version = ScanState.currentVersion
    var fileID = ""
    var modifiedMicros: Int64 = 0
    var prefixHash = ""
    var boundaryHash = ""
    var session: String?
    var model: String?
    var sessionProvider: String?
    var turnProvider: String?
    var historyEndOrdinal: Int64?
    var hasBaseline = false
    var baselineTotal: TokenUsage?
    var baselineLast: TokenUsage?
    var lastTime: Double?
    var sessionTime: Double?
    var recent: [String] = []
    // Optional fields synthesize decodeIfPresent for existing v1 cursors.
    var lastBoundaryMs: Int64?
    var pendingOutputs: [String: Int64]?
    var pendingUnkeyedOutputMs: Int64?
    var lastRecordEventID: String?
    var lastRecordTotal: TokenUsage?
    var lastRecordLast: TokenUsage?

    mutating func clearRecord() {
      lastRecordEventID = nil
      lastRecordTotal = nil
      lastRecordLast = nil
    }
  }

  private struct TimestampParser {
    private let fractional: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    init() {
      fractional = ISO8601DateFormatter()
      fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      plain = ISO8601DateFormatter()
      plain.formatOptions = [.withInternetDateTime]
    }

    func date(_ value: Any?) -> Date? {
      guard let value, !(value is NSNull) else { return nil }
      if let number = value as? NSNumber {
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return date(fromNumericSeconds: number.doubleValue)
      }
      if let text = value as? String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parsed = fractional.date(from: trimmed) { return parsed }
        if let parsed = plain.date(from: trimmed) { return parsed }
        if let numeric = Double(trimmed) { return date(fromNumericSeconds: numeric) }
      }
      return nil
    }

    private func date(fromNumericSeconds raw: Double) -> Date? {
      guard raw.isFinite else { return nil }
      let seconds = raw >= 1_000_000_000_000 ? raw / 1_000 : raw
      guard seconds.isFinite else { return nil }
      return Date(timeIntervalSince1970: seconds)
    }
  }

  private struct Scanner {
    let fallbackSession: String
    let timestamps: TimestampParser
    let emitCutoff: Int64
    var state: ScanState
    var timingHints: [CodexTimingHint] = []
    var legacyAliases: [String: String] = [:]
    var seen: Set<String>
    var events: [Event] = []

    init(
      fallbackSession: String,
      timestamps: TimestampParser,
      state: ScanState,
      emitCutoff: Int64
    ) {
      self.fallbackSession = fallbackSession
      self.timestamps = timestamps
      self.state = state
      self.seen = Set(state.recent)
      self.emitCutoff = emitCutoff
    }

    mutating func consume(line rawLine: Data, lineStart: Int64, lineEnd: Int64) {
      var line = rawLine
      if lineStart == 0, line.count >= 3 {
        let bytes = Array(line.prefix(3))
        if bytes == [0xEF, 0xBB, 0xBF] {
          line = Data(line.dropFirst(3))
        }
      }
      if line.last == 0x0D {
        line.removeLast()
      }
      guard !line.isEmpty,
        Codex.isRelevant(line),
        let parsed = try? JSONSerialization.jsonObject(with: line, options: []),
        let entry = parsed as? [String: Any]
      else {
        return
      }

      let type = Codex.nonEmptyString(entry["type"])
      let payload = entry["payload"] as? [String: Any]

      switch type {
      case "session_meta":
        if let body = payload ?? Optional(entry) {
          processSessionMeta(body, entry: entry)
        }
      case "turn_context":
        if let body = payload ?? Optional(entry) {
          processTurnContext(body, entry: entry)
        }
      case "token_usage_record":
        processTokenCount(payload ?? entry, entry: entry, lineStart: lineStart, lineEnd: lineEnd, record: true)
      case "response_item":
        if let payload {
          let passthrough = payload["internal_chat_message_metadata_passthrough"] as? [String: Any]
          response(
            type: payload["type"] as? String, role: payload["role"] as? String,
            id: payload["id"] as? String,
            created: passthrough?["create_time"] ?? payload["create_time"],
            timestamp: entry["timestamp"])
        }
      case "event_msg":
        if let payload {
          switch payload["type"] as? String {
          case "task_started":
            state.pendingOutputs = nil
            state.pendingUnkeyedOutputMs = nil
            state.lastBoundaryMs = Codex.int64Value(payload["started_at_ms"]) ?? millis(entry["timestamp"])
          case "item_completed":
            guard let item = payload["item"] as? [String: Any] else { return }
            switch item["type"] as? String {
            case "UserMessage":
              state.pendingUnkeyedOutputMs = nil
              state.lastBoundaryMs = Codex.int64Value(payload["completed_at_ms"] ?? item["completed_at_ms"])
                ?? millis(entry["timestamp"])
            case "Reasoning", "AgentMessage":
              output(item["id"] as? String, at: Codex.int64Value(payload["started_at_ms"] ?? item["started_at_ms"]))
            default: break
            }
          default: break
          }
        }
        if let payload, Codex.nonEmptyString(payload["type"]) == "token_count" {
          processTokenCount(payload, entry: entry, lineStart: lineStart, lineEnd: lineEnd)
        }
      case "token_count":
        if let body = payload ?? Optional(entry) {
          processTokenCount(body, entry: entry, lineStart: lineStart, lineEnd: lineEnd)
        }
      default:
        break
      }
    }

    private func millis(_ value: Any?) -> Int64? {
      guard let date = timestamps.date(value) else { return nil }
      return Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded())
    }

    private mutating func output(_ id: String?, at ms: Int64?) {
      guard let ms else { return }
      if let boundary = state.lastBoundaryMs, ms >= boundary {
        state.pendingUnkeyedOutputMs = min(state.pendingUnkeyedOutputMs ?? ms, ms)
      }
      guard let stem = CodexTimingHint.stem(id) else { return }
      var outputs = state.pendingOutputs ?? [:]
      if outputs.count >= 64, outputs[stem] == nil {
        outputs = Dictionary(
          uniqueKeysWithValues: outputs.sorted { $0.value > $1.value }.prefix(32).map { ($0.key, $0.value) })
      }
      outputs[stem] = min(outputs[stem] ?? ms, ms)
      state.pendingOutputs = outputs
    }

    private mutating func response(type: String?, role: String?, id: String?, created: Any?, timestamp: Any?) {
      guard let type else { return }
      if type.hasSuffix("_tool_call_output") || type == "function_call_output"
        || role == "user" || role == "developer" {
        state.pendingUnkeyedOutputMs = nil
        state.lastBoundaryMs = millis(created) ?? millis(timestamp)
      } else if type == "custom_tool_call" || type == "function_call" {
        output(id, at: millis(created))
      }
    }

    mutating func responseEdges(_ head: Data, _ tail: Data) {
      let prefix = String(decoding: head, as: UTF8.self)
      guard let payload = prefix.range(of: #""payload"\s*:\s*\{"#, options: .regularExpression) else { return }
      let fields = prefix[payload.upperBound...]
      let timestamp = prefix[..<payload.lowerBound].firstMatch(of: /"timestamp"\s*:\s*"?([^",}\s]+)/)?.1
      let suffix = String(decoding: tail, as: UTF8.self)
      let metadata = suffix.range(of: "\"internal_chat_message_metadata_passthrough\"")
      let beforeMetadata = metadata.map { suffix[..<$0.lowerBound] } ?? suffix[...]
      let id = fields.firstMatch(of: /"id"\s*:\s*"([^"]+)"/)?.1.description
        ?? beforeMetadata.matches(of: /(?:^|[^A-Za-z0-9_])"id"\s*:\s*"([^"]+)"/).last?.1.description
      let searchTail = metadata
        .map { suffix[$0.upperBound...] } ?? suffix[...]
      let created = searchTail.matches(of: /"create_time"\s*:\s*"?([^",}\s]+)/).last?.1
      response(type: fields.firstMatch(of: /"type"\s*:\s*"([^"]+)"/)?.1.description,
        role: fields.firstMatch(of: /"role"\s*:\s*"([^"]+)"/)?.1.description,
        id: id,
        created: created.map(String.init), timestamp: timestamp.map(String.init))
    }

    private mutating func processSessionMeta(_ payload: [String: Any], entry: [String: Any]) {
      let identity =
        Codex.nonEmptyString(payload["id"])
        ?? Codex.nonEmptyString(payload["session_id"])
      let sessionChanged = identity != nil && state.session != identity
      if let identity {
        if sessionChanged {
          resetSession()
          state.session = identity
        }
      }

      if let model = Codex.nonEmptyString(payload["model"]) {
        state.model = model
      }
      if let provider = Codex.nonEmptyString(payload["model_provider"])
        ?? Codex.nonEmptyString(payload["provider"])
      {
        state.sessionProvider = provider
        state.turnProvider = nil
      }

      if let history = (payload["history_base"] as? [String: Any])
        ?? (entry["history_base"] as? [String: Any])
      {
        state.historyEndOrdinal = Codex.int64Value(history["end_ordinal_exclusive"])
      } else if sessionChanged {
        state.historyEndOrdinal = nil
      }

      if let time = firstTimestamp(entry, payload) {
        state.sessionTime = time.timeIntervalSince1970
        state.lastTime = time.timeIntervalSince1970
      }
    }

    private mutating func processTurnContext(_ payload: [String: Any], entry: [String: Any]) {
      if let model = Codex.nonEmptyString(payload["model"]) {
        state.model = model
      }
      if let provider = Codex.nonEmptyString(payload["model_provider"])
        ?? Codex.nonEmptyString(payload["provider"])
      {
        state.turnProvider = provider
      } else {
        state.turnProvider = nil
      }
      if let time = firstTimestamp(entry, payload) {
        state.lastTime = time.timeIntervalSince1970
      }
    }

    private mutating func processTokenCount(
      _ payload: [String: Any],
      entry: [String: Any],
      lineStart: Int64,
      lineEnd: Int64, record: Bool = false
    ) {
      let info = payload["info"] as? [String: Any]
      let totalRaw = record ? payload["thread_token_usage"] : info?["total_token_usage"] ?? payload["total_token_usage"]
      let lastRaw = record ? payload["usage"] : info?["last_token_usage"] ?? payload["last_token_usage"]
      guard let lastUsage = Codex.parseTokenUsage(lastRaw) else { return }
      let totalUsage = Codex.parseTokenUsage(totalRaw)

      let ordinal =
        Codex.int64Value(entry["ordinal"])
        ?? Codex.int64Value(payload["ordinal"])
      if let cutoff = state.historyEndOrdinal, let ordinal, ordinal < cutoff {
        return
      }

      if let model = Codex.nonEmptyString(payload["model"])
        ?? Codex.nonEmptyString(info?["model"])
      {
        state.model = model
      }
      if let provider = Codex.nonEmptyString(payload["model_provider"])
        ?? Codex.nonEmptyString(payload["provider"])
      {
        state.turnProvider = provider
      }
      if state.session == nil,
        let session = Codex.nonEmptyString(payload["session_id"])
          ?? Codex.nonEmptyString(payload["thread_id"])
      {
        state.session = session
      }

      let explicitTime = firstTimestamp(entry, payload)
      let eventTime: Date
      let timeKey: String
      if let explicitTime {
        state.lastTime = explicitTime.timeIntervalSince1970
        eventTime = explicitTime
        timeKey = "t:\(explicitTime.timeIntervalSince1970.bitPattern)"
      } else if let fallback = state.lastTime ?? state.sessionTime {
        eventTime = Date(timeIntervalSince1970: fallback)
        if let ordinal {
          timeKey = "o:\(ordinal)"
        } else {
          timeKey = "l:\(lineStart)"
        }
      } else {
        updateBaseline(total: totalUsage, last: lastUsage)
        return
      }

      let shouldEmit = shouldEmitEvent(total: totalUsage, last: lastUsage)
      updateBaseline(total: totalUsage, last: lastUsage)
      let session = state.session ?? ""
      if !shouldEmit, !record, let request = state.lastRecordEventID,
        let previousLast = state.lastRecordLast,
        (totalUsage != nil && totalUsage == state.lastRecordTotal)
          || (totalUsage?.total != nil && totalUsage?.total == state.lastRecordTotal?.total)
          || (totalUsage == nil && state.lastRecordTotal == nil && lastUsage == previousLast) {
        let legacy = Codex.makeEventID(session: session.isEmpty ? fallbackSession : session,
          timeKey: timeKey, total: totalUsage, last: lastUsage)
        if timingHints.last?.eventID == request {
          timingHints[timingHints.count - 1].legacyID = legacy
        } else if lineEnd > emitCutoff {
          legacyAliases[request] = legacy
        }
        state.clearRecord()
      }
      guard shouldEmit, lastUsage.measured else { return }
      state.clearRecord()
      let provider = Codex.canonicalProvider(
        model: state.model,
        turnProvider: state.turnProvider,
        sessionProvider: state.sessionProvider
      )
      let id = Codex.makeEventID(
        session: session.isEmpty ? fallbackSession : session,
        timeKey: timeKey,
        total: totalUsage,
        last: lastUsage
      )
      let isNew = remember(id)
      guard lineEnd > emitCutoff, isNew else { return }

      let cached = lastUsage.cached
      let cacheWrite = lastUsage.cacheWrite
      let cacheFloor = Codex.saturatingAdd(cached ?? 0, cacheWrite ?? 0)
      let totalInput: Int64
      if let rawInput = lastUsage.input {
        // Codex input_tokens already includes cached input. Never add it twice.
        totalInput = max(rawInput, cacheFloor)
      } else {
        totalInput = Codex.saturatingAdd(
          Codex.saturatingAdd(lastUsage.uncached ?? 0, cached ?? 0),
          cacheWrite ?? 0
        )
      }

      var duration: Int?
      var first: Int?
      if record, let end = millis(entry["timestamp"]) {
        state.lastRecordEventID = id
        state.lastRecordTotal = totalUsage
        state.lastRecordLast = lastUsage
        let stem = CodexTimingHint.stem(payload["response_id"])
        let unkeyed = state.pendingUnkeyedOutputMs
        state.pendingUnkeyedOutputMs = nil
        if let start = state.lastBoundaryMs {
          let keyed = stem.flatMap { state.pendingOutputs?.removeValue(forKey: $0) }
          let generated = keyed ?? (unkeyed.flatMap { $0 >= start ? $0 : nil })
          if let generated, let timing = CodexTimingHint.timing(start: start, first: generated, end: end) {
            duration = timing.duration
            first = timing.first
          }
        }
        timingHints.append(CodexTimingHint(eventID: id, stem: stem, completedMs: end))
      }
      events.append(
        Event(
          id: id,
          time: eventTime,
          provider: provider,
          model: state.model ?? "-",
          session: session,
          input: Int(clamping: totalInput),
          cached: cached.map { Int(clamping: $0) },
          output: Int(clamping: lastUsage.output ?? 0),
          write: cacheWrite.map { Int(clamping: $0) },
          reasoning: lastUsage.reasoning.map { Int(clamping: $0) },
          account: nil,
          duration: duration,
          first: first,
          status: nil,
          source: "native",
          cost: nil,
          currency: nil
        ))
    }

    private func shouldEmitEvent(total: TokenUsage?, last: TokenUsage) -> Bool {
      guard last.measured else { return false }
      guard state.hasBaseline else { return true }

      if let total {
        if let previous = state.baselineTotal {
          if let currentTotal = total.total, let previousTotal = previous.total {
            return currentTotal != previousTotal
          }
          return total != previous
        }
        if let previousLast = state.baselineLast,
          total == previousLast, last == previousLast
        {
          return false
        }
        return true
      }

      if let previousLast = state.baselineLast {
        return last != previousLast
      }
      return true
    }

    private mutating func updateBaseline(total: TokenUsage?, last: TokenUsage) {
      state.hasBaseline = true
      if let total {
        state.baselineTotal = total
      }
      state.baselineLast = last
    }

    private mutating func remember(_ id: String) -> Bool {
      guard seen.insert(id).inserted else { return false }
      state.recent.append(id)
      if state.recent.count > Codex.recentIDLimit {
        state.recent.removeFirst(state.recent.count - Codex.recentIDLimit)
      }
      return true
    }

    private mutating func resetSession() {
      state.lastBoundaryMs = nil
      state.pendingOutputs = nil
      state.pendingUnkeyedOutputMs = nil
      state.clearRecord()
      state.session = nil
      state.model = nil
      state.sessionProvider = nil
      state.turnProvider = nil
      state.historyEndOrdinal = nil
      state.hasBaseline = false
      state.baselineTotal = nil
      state.baselineLast = nil
      state.lastTime = nil
      state.sessionTime = nil
    }

    private func firstTimestamp(_ entry: [String: Any], _ payload: [String: Any]) -> Date? {
      timestamps.date(entry["timestamp"])
        ?? timestamps.date(payload["timestamp"])
        ?? timestamps.date(payload["time"])
    }
  }

  private static func scan(url: URL, from startOffset: Int64, scanner: inout Scanner) throws
    -> Int64
  {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(startOffset))

    // Image and tool payloads can occupy hundreds of MiB on a single line.
    // Keep only bounded metadata lines and never advance beyond the last newline.
    let limit = 8 * 1024 * 1024
    var pending = Data()
    var tail: Data?
    var discarded = false
    var base = startOffset
    var consumedOffset = startOffset
    while true {
      guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
      autoreleasepool {
        var i = chunk.startIndex
        while i < chunk.endIndex {
          let end = chunk[i...].firstIndex(of: 10) ?? chunk.endIndex
          if !discarded {
            var part = chunk[i..<end]
            if pending.count < 512 {
              let n = min(512 - pending.count, part.count)
              pending.append(part.prefix(n))
              part = part.dropFirst(n)
              if pending.count == 512, pending.range(of: Data("response_item".utf8)) != nil,
                String(decoding: pending, as: UTF8.self).firstMatch(of: /"type"\s*:\s*"response_item"/) != nil {
                tail = Data()
              }
            }
            if tail != nil {
              if part.count >= 1024 {
                tail = Data(part.suffix(1024))
              } else {
                let drop = max(0, (tail?.count ?? 0) + part.count - 1024)
                tail?.removeFirst(drop)
                tail?.append(part)
              }
            } else if pending.count + part.count > limit {
              discarded = true
              pending = Data()
            } else {
              pending.append(part)
            }
          }
          if end < chunk.endIndex {
            let next = base + Int64(end - chunk.startIndex) + 1
            if let suffix = tail {
              if next - consumedOffset <= 1537 {
                pending.append(suffix)
                scanner.consume(line: pending, lineStart: consumedOffset, lineEnd: next)
              } else {
                scanner.responseEdges(pending, suffix)
              }
              tail = nil
            } else if !discarded && !pending.isEmpty {
              scanner.consume(line: pending, lineStart: consumedOffset, lineEnd: next)
            }
            consumedOffset = next
            pending = Data()
            discarded = false
          }
          i = end + 1
        }
      }
      base += Int64(chunk.count)
    }

    return consumedOffset
  }

  private static func isRelevant(_ line: Data) -> Bool {
    for marker in relevantMarkers where line.range(of: marker) != nil {
      return true
    }
    return false
  }

  private static func fileSnapshot(for url: URL) throws -> FileSnapshot {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    if let type = attributes[.type] as? FileAttributeType, type != .typeRegular {
      throw ReadFailure.notRegularFile
    }
    let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0
    let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    let created = (attributes[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let createdMicros = Int64((created * 1_000_000).rounded())
    let modifiedMicros = Int64((modified * 1_000_000).rounded())
    return FileSnapshot(
      size: size,
      fileID: "\(device):\(inode):\(createdMicros)",
      modifiedMicros: modifiedMicros
    )
  }

  private static func isLineBoundary(url: URL, offset: Int64) throws -> Bool {
    guard offset > 0 else { return true }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset - 1))
    return try handle.read(upToCount: 1)?.first == 0x0A
  }

  private static func hasMatchingPrefix(
    url: URL,
    offset: Int64,
    fileSize: Int64,
    prefixHash: String,
    boundaryHash: String
  ) -> Bool {
    guard offset > 0, fileSize >= offset, !prefixHash.isEmpty, !boundaryHash.isEmpty else {
      return false
    }
    guard let current = try? prefixAndBoundaryHashes(url: url, offset: offset) else {
      return false
    }
    return current.prefix == prefixHash && current.boundary == boundaryHash
  }

  private static func prefixAndBoundaryHashes(url: URL, offset: Int64) throws -> (
    prefix: String, boundary: String
  ) {
    guard offset > 0 else { return ("", "") }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    let prefixBytes = min(prefixLength, offset)
    try handle.seek(toOffset: 0)
    let prefixData = try readExactly(prefixBytes, from: handle)

    let boundaryBytes = min(boundaryLength, offset)
    try handle.seek(toOffset: UInt64(offset - boundaryBytes))
    let boundaryData = try readExactly(boundaryBytes, from: handle)

    return (sha256Hex(prefixData), sha256Hex(boundaryData))
  }

  private static func readExactly(_ count: Int64, from handle: FileHandle) throws -> Data {
    var result = Data()
    var remaining = Int(count)
    while remaining > 0 {
      let chunk = try handle.read(upToCount: remaining) ?? Data()
      if chunk.isEmpty { break }
      result.append(chunk)
      remaining -= chunk.count
    }
    return result
  }

  private static func decodeState(_ raw: String) -> ScanState? {
    guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(ScanState.self, from: data)
  }

  private static func resetScanState(_ state: inout ScanState) {
    let recent = state.recent
    state = ScanState()
    state.recent = recent
  }

  private static func makeEventID(
    session: String,
    timeKey: String,
    total: TokenUsage?,
    last: TokenUsage
  ) -> String {
    func field(_ value: String) -> String {
      "\(value.utf8.count):\(value)"
    }
    let parts = [
      field("codex-event-v1"),
      field(session),
      field(timeKey),
      field(total?.canonical ?? "nil"),
      field(last.canonical),
    ]
    return "codex-" + sha256Hex(Data(parts.joined(separator: "|").utf8))
  }

  private static func canonicalProvider(
    model: String?,
    turnProvider: String?,
    sessionProvider: String?
  ) -> String {
    if indicatesDeepSeek(model) {
      return "DeepSeek"
    }
    if let turnProvider {
      return indicatesDeepSeek(turnProvider) ? "DeepSeek" : "Codex"
    }
    if let sessionProvider {
      return indicatesDeepSeek(sessionProvider) ? "DeepSeek" : "Codex"
    }
    return "Codex"
  }

  private static func indicatesDeepSeek(_ raw: String?) -> Bool {
    guard let raw else { return false }
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return false }
    if normalized.contains("deepseek") { return true }
    let components = normalized.split { character in
      !character.isLetter && !character.isNumber
    }
    return components.contains("ds4")
  }

  private static func parseTokenUsage(_ value: Any?) -> TokenUsage? {
    guard let dictionary = value as? [String: Any] else { return nil }
    let input = firstInt64(dictionary, keys: ["input_tokens", "inputTokens", "prompt_tokens"])
    let uncached = firstInt64(
      dictionary,
      keys: ["uncached_input_tokens", "uncachedInputTokens", "prompt_cache_miss_tokens"]
    )
    let cached = firstInt64(
      dictionary,
      keys: ["cached_input_tokens", "cachedInputTokens", "prompt_cache_hit_tokens"]
    )
    let cacheWrite = firstInt64(
      dictionary,
      keys: [
        "cache_write_input_tokens",
        "cacheWriteInputTokens",
        "cache_creation_input_tokens",
        "cacheCreationInputTokens",
      ]
    )
    let output = firstInt64(
      dictionary, keys: ["output_tokens", "outputTokens", "completion_tokens"])
    let reasoning = firstInt64(
      dictionary,
      keys: ["reasoning_output_tokens", "reasoningOutputTokens", "reasoning_tokens"]
    )
    let total = firstInt64(dictionary, keys: ["total_tokens", "totalTokens"])

    let hasAnyValue = [input, uncached, cached, cacheWrite, output, reasoning, total]
      .contains { $0 != nil }
    guard hasAnyValue else { return nil }
    return TokenUsage(
      input: input,
      uncached: uncached,
      cached: cached,
      cacheWrite: cacheWrite,
      output: output,
      reasoning: reasoning,
      total: total
    )
  }

  private static func firstInt64(_ dictionary: [String: Any], keys: [String]) -> Int64? {
    for key in keys {
      if let value = dictionary[key], let parsed = int64Value(value) {
        return parsed
      }
    }
    return nil
  }

  private static func int64Value(_ value: Any?) -> Int64? {
    guard let value, !(value is NSNull) else { return nil }
    if let number = value as? NSNumber {
      guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
      let parsed = number.doubleValue
      guard parsed.isFinite, parsed >= 0, parsed < 9_223_372_036_854_775_808.0 else { return nil }
      guard parsed.rounded() == parsed else { return nil }
      return Int64(parsed)
    }
    if let text = value as? String {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, let parsed = Int64(trimmed), parsed >= 0 else { return nil }
      return parsed
    }
    return nil
  }

  private static func nonEmptyString(_ value: Any?) -> String? {
    guard let string = value as? String,
      !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return nil
    }
    return string
  }

  private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? .max : sum
  }

  private static func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    let digits: [Character] = Array("0123456789abcdef")
    var hex = ""
    hex.reserveCapacity(64)
    for byte in digest {
      hex.append(digits[Int(byte >> 4)])
      hex.append(digits[Int(byte & 0x0F)])
    }
    return hex
  }
}
