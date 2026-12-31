import CryptoKit
import Foundation

public enum Claude {
  // Only decode accounting fields. Unknown fields, including content blocks, are skipped.
  private struct Row: Decodable {
    let type: String
    let sessionId, requestId, timestamp: String?
    let message: Message?
    struct Message: Decodable {
      let id, model: String?
      let usage: Usage?
    }
    struct Usage: Decodable {
      let input_tokens, cache_read_input_tokens, cache_creation_input_tokens, output_tokens: Int?
    }
  }
  private struct Counts: Codable {
    let output, input: Int
  }
  private struct ScanState: Codable {
    var file = "", boundary = ""
    var order = [String]()
    var recent = [String: Counts]()
  }

  static func safeName(_ value: String) -> Bool {
    !value.contains("/") && !value.contains("\\")
      && value.range(
        of: #"(?i)[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}|^sk-|bearer |cookie:"#,
        options: .regularExpression) == nil
  }

  public static func isClaudeJSONL(_ url: URL) -> Bool {
    if url.path.contains("/.claude/projects/") { return true }
    guard let file = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: 8192) else { return false }
    let prefix = String(decoding: data, as: UTF8.self)
    return prefix.range(
      of:
        #""type"\s*:\s*"(assistant|user|file-history-snapshot|queue-operation|progress|last-prompt)""#,
      options: .regularExpression) != nil
      && prefix.range(
        of: #""type"\s*:\s*"(session_meta|token_count)""#, options: .regularExpression) == nil
  }

  private static func provider(_ model: String) -> String {
    let full = model.lowercased()
    let base = full.split(separator: "/").last.map(String.init) ?? full
    if full.contains("deepseek")
      || base.range(of: #"(^|[^a-z0-9])ds4([^a-z0-9]|$)"#, options: .regularExpression) != nil
    {
      return "DeepSeek"
    }
    if base == "o3" || ["gpt-", "o1-", "o3-", "o4-"].contains(where: base.hasPrefix) {
      return "Codex"
    }
    return "Claude Code"
  }

  public static func read(_ url: URL, cursor: inout Cursor) throws -> [Event] {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let size = try file.seekToEnd()
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    let identity = "\(attrs[.systemNumber] ?? 0):\(attrs[.systemFileNumber] ?? 0)"
    func fingerprint(_ end: UInt64) throws -> String {
      let count = min(end, 4096)
      try file.seek(toOffset: 0)
      var data = try file.read(upToCount: Int(count)) ?? Data()
      try file.seek(toOffset: end - count)
      data.append(try file.read(upToCount: Int(count)) ?? Data())
      return Data(SHA256.hash(data: data)).base64EncodedString()
    }
    let decoder = JSONDecoder()
    var state = (try? decoder.decode(ScanState.self, from: Data(cursor.state.utf8))) ?? ScanState()
    var offset = UInt64(max(0, cursor.offset))
    if try state.file != identity || offset > size || state.boundary != fingerprint(offset) {
      state = ScanState()
      state.file = identity
      offset = 0
    }
    try file.seek(toOffset: offset)
    let fallback = url.deletingPathExtension().lastPathComponent
    var events = [Event]()
    var indices = [String: Int]()
    let iso = ISO8601DateFormatter()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions.insert(.withFractionalSeconds)
    func consume(_ data: Data) {
      guard let row = try? decoder.decode(Row.self, from: data), row.type == "assistant",
        let message = row.message, let usage = message.usage, let model = message.model,
        model.range(
          of: #"^(?:[a-zA-Z0-9_.-]+/)?[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$"#,
          options: .regularExpression) != nil,
        model.components(separatedBy: "/").allSatisfy(safeName),
        let timestamp = row.timestamp,
        let time = fractional.date(from: timestamp) ?? iso.date(from: timestamp)
      else { return }
      let plain = usage.input_tokens ?? 0
      let cached = usage.cache_read_input_tokens ?? 0
      let write = usage.cache_creation_input_tokens ?? 0
      let output = usage.output_tokens ?? 0
      guard [plain, cached, write, output].allSatisfy({ (0...Int(Int32.max)).contains($0) }) else {
        return
      }
      let input = plain + cached + write
      guard input + output > 0 else { return }
      let session = LocalConfig.digest(row.sessionId.flatMap { $0.isEmpty ? nil : $0 } ?? fallback)
      let key =
        [message.id, row.requestId].compactMap { $0 }.first { !$0.isEmpty }
        ?? "\(timestamp)|\(plain)|\(cached)|\(write)|\(output)"
      let id = "claude-" + LocalConfig.digest("claude-msg-v1|\(session)|\(key)")
      if let old = state.recent[id],
        output < old.output || (output == old.output && input <= old.input)
      {
        return
      }
      if let index = indices[id],
        output < events[index].output
          || (output == events[index].output && input <= events[index].input)
      {
        return
      }
      if state.recent[id] != nil { state.order.removeAll { $0 == id } }
      state.order.append(id)
      state.recent[id] = Counts(output: output, input: input)
      if state.order.count > 512 { state.recent.removeValue(forKey: state.order.removeFirst()) }
      let event = Event(
        id: id, time: time, provider: provider(model), model: model, session: session,
        input: input, cached: cached, output: output, write: write)
      if let index = indices[id] {
        events[index] = event
      } else {
        indices[id] = events.count
        events.append(event)
      }
    }

    var line = Data()
    var skipped = false
    var position = offset
    while position < size {
      try Task.checkCancellation()
      guard let chunk = try file.read(upToCount: Int(min(65536, size - position))), !chunk.isEmpty
      else { break }
      var start = chunk.startIndex
      while start < chunk.endIndex {
        let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
        if line.count + end - start > 8 * 1024 * 1024 { skipped = true }
        if !skipped { line.append(chunk[start..<end]) }
        if end < chunk.endIndex {
          if !skipped { consume(line) }
          line.removeAll(keepingCapacity: true)
          skipped = false
          offset = position + UInt64(end + 1)
        }
        start = end + 1
      }
      position += UInt64(chunk.count)
    }
    state.boundary = try fingerprint(offset)
    cursor.state = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    cursor.offset = Int64(offset)
    return events
  }
}

public enum ClaudeQuota {
  public static let cacheTag = "本地缓存"
  public static let ccsTag = "CCS 缓存"
  private static let maxConfigBytes: Int64 = 16 * 1024 * 1024

  private static func isRealDirectory(_ url: URL) -> Bool {
    guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    else { return false }
    return info.isDirectory == true && info.isSymbolicLink == false
  }

  private static func readSafeJSON(_ url: URL) -> (record: Record, modified: Date)? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var st = stat()
    guard fstat(fd, &st) == 0,
      (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size > 0, st.st_size <= maxConfigBytes,
      let data = try? handle.readToEnd(),
      let record = (try? JSONSerialization.jsonObject(with: data)) as? Record
    else { return nil }
    let modified = Date(
      timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)
        + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000)
    return (record, modified)
  }

  private static func plan(_ account: Record) -> String? {
    let values = [
      "organizationRateLimitTier", "seatTier", "organizationType", "plan", "rateLimitTier",
    ]
    .compactMap { (account[$0] as? String)?.lowercased() }
    for (token, label) in [
      ("max_20x", "Max 20x"), ("max_5x", "Max 5x"), ("max", "Max"),
      ("enterprise", "Enterprise"), ("team", "Team"), ("pro", "Pro"),
    ] {
      if values.contains(where: { $0 == token || $0.hasSuffix("_" + token) }) { return label }
    }
    return nil
  }

  private static func number(_ raw: Any?) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite
    else { return nil }
    return n.doubleValue
  }

  private static func buckets(_ usage: Record) -> [Bucket] {
    let limits = usage["limits"] as? [Record] ?? []
    let specs = [
      ("five_hour", "5h", "session"), ("seven_day", "7d", "weekly_all"),
      ("seven_day_opus", "Opus 7d", ""), ("seven_day_sonnet", "Sonnet 7d", ""),
    ]
    return specs.compactMap { key, label, kind in
      if let item = usage[key] as? Record,
        let used = number(item["utilization_precise"]) ?? number(item["utilization"])
      {
        return Bucket(label, min(100, max(0, 100 - used)), quotaDate(item["resets_at"]))
      }
      guard !kind.isEmpty, let item = limits.first(where: { $0["kind"] as? String == kind }),
        let used = number(item["percent_precise"]) ?? number(item["percent"])
      else { return nil }
      return Bucket(
        label, min(100, max(0, 100 - used)), quotaDate(item["resets_at"] ?? item["resetsAt"]))
    }
  }

  public static func read(home: URL, config: LocalConfig? = nil, now: Date = Date()) -> [Quota] {
    let fm = FileManager.default
    let accounts = config?.claudeAccounts ?? []
    let ccSwitchRoot = home.appendingPathComponent(".cc-switch")
    let root = ccSwitchRoot.appendingPathComponent("claude-accounts")
    var files: [(URL, String?)] = [(home.appendingPathComponent(".claude.json"), nil)]
    if isRealDirectory(ccSwitchRoot), isRealDirectory(root) {
      let dirs =
        (try? fm.contentsOfDirectory(
          at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
      for dir in dirs.sorted(by: { $0.path < $1.path }) {
        let configDir = dir.appendingPathComponent("config")
        guard isRealDirectory(dir), isRealDirectory(configDir),
          let hash = LocalConfig.accountHash(dir.lastPathComponent)
        else { continue }
        files.append((configDir.appendingPathComponent(".claude.json"), hash))
      }
    }
    var candidates = [(quota: Quota, uuid: String?, tier: String?)]()
    for (file, local) in files {
      guard let loaded = readSafeJSON(file),
        let cache = loaded.record["cachedUsageUtilization"] as? Record,
        let usage = cache["utilization"] as? Record
      else { continue }
      let raw = loaded.record
      let windows = buckets(usage)
      guard !windows.isEmpty else { continue }
      let oauth = raw["oauthAccount"] as? Record ?? [:]
      let cached = LocalConfig.accountHash(cache["accountUuid"])
      let owner = LocalConfig.accountHash(oauth["accountUuid"])
      let uuid = cached ?? owner
      let consistent = cached == nil || owner == nil || cached == owner
      let email = consistent ? LocalConfig.accountHash(oauth["emailAddress"]) : nil
      let account =
        accounts.first { uuid != nil && $0.accountUuidHash == uuid }
        ?? accounts.first {
          email != nil && $0.emailHash == email && (uuid == nil || $0.accountUuidHash == nil)
        }
        ?? accounts.first {
          local != nil && $0.ccSwitchLocalIdHash == local
            && (uuid == nil || $0.accountUuidHash == nil)
        }
      let tier = consistent ? plan(oauth) : nil
      let detail = [account?.label, tier].compactMap { $0 }.joined(separator: " · ")
      var time = loaded.modified
      if let t = number(cache["fetchedAtMs"]), t > 0, t <= 8.64e15 {
        time = Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t)
      }
      let id =
        account.map { "claude-" + $0.id } ?? local.map { "claude-ccs-" + $0.prefix(12) } ?? "claude"
      let q = Quota(
        id, "Claude Code", detail, windows, time: time,
        sourceTag: local == nil ? cacheTag : ccsTag,
        accountId: account?.id ?? uuid.map { String($0.prefix(16)) } ?? "local",
        accountLabel: account?.label, isStale: now.timeIntervalSince(time) > 3600)
      candidates.append((q, uuid, tier))
    }
    candidates.sort {
      if $0.quota.time != $1.quota.time { return $0.quota.time > $1.quota.time }
      return $0.quota.sourceTag == cacheTag && $1.quota.sourceTag != cacheTag
    }
    var ids = Set<String>()
    var uuids = Set<String>()
    var result = [Quota]()
    for candidate in candidates {
      var quota = candidate.quota
      let uuid = candidate.uuid
      // A fresher primary cache may lack the email or local ID used by the matching CCS copy.
      if quota.accountLabel == nil, let uuid,
        let known = candidates.first(where: { $0.uuid == uuid && $0.quota.accountLabel != nil })?
          .quota
      {
        quota.id = known.id
        quota.accountId = known.accountId
        quota.accountLabel = known.accountLabel
        quota.detail = [known.accountLabel, candidate.tier].compactMap { $0 }.joined(
          separator: " · ")
      }
      guard !ids.contains(quota.id), uuid.map({ !uuids.contains($0) }) ?? true else { continue }
      ids.insert(quota.id)
      if let uuid { uuids.insert(uuid) }
      result.append(quota)
    }
    func rank(_ q: Quota) -> Int {
      accounts.firstIndex { "claude-" + $0.id == q.id } ?? accounts.count
    }
    return result.sorted { rank($0) < rank($1) }
  }
}
