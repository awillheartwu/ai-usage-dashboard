import CryptoKit
import Foundation
import SQLite3

struct CodexTimingHint {
  let eventID: String
  let stem: String?
  let completedMs: Int64

  static func stem(_ value: Any?) -> String? {
    guard let text = value as? String, let separator = text.firstIndex(of: "_") else { return nil }
    let stem = text[text.index(after: separator)...].utf8.prefix(16)
    guard stem.count == 16,
      stem.allSatisfy({
        (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
      })
    else { return nil }
    return String(decoding: stem, as: UTF8.self).lowercased()
  }

  static func timing(start: Int64, first: Int64, end: Int64) -> (duration: Int, first: Int)? {
    guard start > 0, start <= first, first < end, end - start <= 1_800_000 else { return nil }
    return (Int(end - start), Int(first - start))
  }

  static func sessionKey(_ session: String) -> String {
    Data(SHA256.hash(data: Data(session.utf8))).base64EncodedString()
  }
}

struct CodexLogsCursor: Codable, Equatable {
  var inode: UInt64 = 0
  var lastLogID: Int64 = 0
  var starts: [String: Int64] = [:]
}

enum CodexLogs {
  struct Sample: Codable, Equatable {
    var start: Int64
    var first: Int64?
  }

  static func read(_ url: URL, cursor: inout CodexLogsCursor, since: Int64) -> [String: Sample] {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      attrs[.type] as? FileAttributeType == .typeRegular,
      let inode = attrs[.systemFileNumber] as? UInt64
    else { return [:] }
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
      let db = handle
    else {
      sqlite3_close(handle)
      return [:]
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 2000)
    guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return [:] }
    defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }

    var bounds: OpaquePointer?
    defer { sqlite3_finalize(bounds) }
    guard sqlite3_prepare_v2(db, "SELECT MAX(id) FROM logs", -1, &bounds, nil) == SQLITE_OK,
      sqlite3_step(bounds) == SQLITE_ROW
    else { return [:] }
    let high = sqlite3_column_int64(bounds, 0)
    var next = cursor
    if next.inode != inode || high < next.lastLogID { next = CodexLogsCursor(inode: inode) }
    next.starts = next.starts.filter { $0.value >= since }
    if high == next.lastLogID {
      cursor = next
      return [:]
    }

    // Filter before crossing the SQLite boundary. Only matching fields survive this read.
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    for body in ["feedback_log_body", "body"] {
      let sql = """
        SELECT ts, ts_nanos, thread_id, target, file, \(body) FROM logs
        WHERE id > ? AND ts >= ? AND (
          (target='feedback_tags' AND file='core/src/session/turn.rs'
            AND instr(\(body),'try_run_sampling_request{') AND instr(\(body),'model="'))
          OR (target='codex_core::stream_events_utils' AND instr(\(body),'Output item item_type="')
            AND NOT instr(\(body),'handle_output_item_done')))
        ORDER BY id ASC
        """
      if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK { break }
    }
    guard let statement, sqlite3_bind_int64(statement, 1, next.lastLogID) == SQLITE_OK,
      sqlite3_bind_int64(statement, 2, since / 1000) == SQLITE_OK
    else { return [:] }
    var samples: [String: Sample] = [:]
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE:
        next.lastLogID = high
        cursor = next
        return samples
      case SQLITE_ROW: break
      default: return [:]
      }
      let seconds = sqlite3_column_int64(statement, 0)
      let nanos = sqlite3_column_int64(statement, 1)
      guard seconds > 0, seconds < Int64.max / 1000, (0..<1_000_000_000).contains(nanos),
        let thread = sqlite3_column_text(statement, 2), thread.pointee != 0
      else { continue }
      let time = seconds * 1000 + nanos / 1_000_000
      let session = CodexTimingHint.sessionKey(String(cString: thread))
      let feedback =
        sqlite3_column_text(statement, 3).map { String(cString: $0) } == "feedback_tags"
      if feedback,
        sqlite3_column_text(statement, 4).map({ String(cString: $0) }) == "core/src/session/turn.rs"
      {
        next.starts[session] = time
        continue
      }
      guard let start = next.starts[session], time >= start, time - start <= 1_800_000,
        let bytes = sqlite3_column_text(statement, 5)
      else { continue }
      let body = String(cString: bytes)
      func field(_ name: String) -> String? {
        guard let range = body.range(of: name + "=\""),
          let end = body[range.upperBound...].firstIndex(of: "\"")
        else { return nil }
        return String(body[range.upperBound..<end])
      }
      guard let stem = CodexTimingHint.stem(field("item_id"))
      else { continue }
      let key = session + stem
      if let type = field("item_type"),
        ["reasoning", "message", "custom_tool_call", "function_call", "web_search_call"].contains(
          type)
      {
        let first = min(samples[key]?.first ?? time, time)
        samples[key, default: Sample(start: start)].first = first
      }
      if samples.count > 5000 {
        samples = Dictionary(
          uniqueKeysWithValues: samples.sorted { $0.value.start > $1.value.start }.prefix(4000).map
          { ($0.key, $0.value) })
      }
    }
  }
}
