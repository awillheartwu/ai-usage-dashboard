import CryptoKit
import Foundation

typealias Record = [String: Any]
public enum DataIssue: Error, LocalizedError {
  case login, format, denied, offline
  public var errorDescription: String? {
    switch self {
    case .login: return "请登录或重新授权"
    case .format: return "未找到有效窗口，请检查版本与账号"
    case .denied: return "需要账号验证或授权"
    case .offline: return "暂时无法读取数据源"
    }
  }
}
func quotaDate(_ x: Any?) -> Date? {
  guard let s = x as? String else { return nil }
  let f = ISO8601DateFormatter()
  if let d = f.date(from: s) { return d }
  f.formatOptions.insert(.withFractionalSeconds)
  return f.date(from: s)
}
public enum AdditionalQuota {
  public static func geminiURL(slot: Int) throws -> URL {
    guard (0...9).contains(slot) else { throw DataIssue.format }
    var u = URLComponents()
    u.scheme = "https"
    u.host = "gemini.google.com"
    u.path = "/u/\(slot)/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
    let variables =
      #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]},"includeUsageLimits":true}"#
    u.queryItems = [
      .init(name: "query_signature", value: "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg="),
      .init(name: "variables", value: variables),
    ]
    guard let url = u.url else { throw DataIssue.format }
    return url
  }
  public static func gemini(_ text: String, slot: Int) throws -> Quota {
    var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if body.hasPrefix(")]}'") { body.removeFirst(4) }
    guard !body.isEmpty, !body.hasPrefix("<") else { throw DataIssue.login }
    guard let list = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [Record] else {
      throw DataIssue.format
    }
    var failure = DataIssue.format
    for item in list {
      guard let data = item["data"] as? Record else { continue }
      if data["viewer"] is NSNull {
        failure = .login
        continue
      }
      guard let viewer = data["viewer"] as? Record else { continue }
      let group = viewer["if_can_see_usage_limits"] as? Record
      let nested = (group?["rpcs"] as? Record)?["getUsageInfo"]
      let raw = nested ?? (viewer["rpcs"] as? Record)?["getUsageInfo"]
      if raw is NSNull || (raw == nil && viewer["if_can_see_usage_limits"] is NSNull) {
        let errors = (item["errors"] as? [Record] ?? []).filter {
          guard let path = $0["path"] as? [String] else { return false }
          if raw == nil { return path.starts(with: ["viewer", "if_can_see_usage_limits"]) }
          return path
            == (nested == nil
              ? ["viewer", "rpcs", "getUsageInfo"]
              : ["viewer", "if_can_see_usage_limits", "rpcs", "getUsageInfo"])
        }
        if !errors.isEmpty
          && errors.allSatisfy({ error in
            let status = (error["extensions"] as? Record)?["status"]
            let code = (status as? Record)?["code"] ?? status
            return ["7", "16"].contains(String(describing: code ?? ""))
          })
        {
          failure = .denied
        }
        continue
      }
      guard let value = raw as? Record, let pools = value["pools"] as? [Record] else { continue }
      var result = [Bucket]()
      for (type, label) in [("GXU_FIVE_HOURLY", "5h"), ("GXU_WEEKLY", "7d")] {
        guard let pool = pools.first(where: { $0["poolType"] as? String == type }),
          let number = pool["percentageUsed"] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue >= 0
        else { continue }
        result.append(
          Bucket(
            label, max(0, 100 - number.doubleValue * 100),
            quotaDate((pool["gxu"] as? Record)?["windowRefreshesAt"])))
      }
      guard !result.isEmpty else { continue }
      let pro = value["subscriptionTier"] as? String == "TIER1" ? " · Pro" : ""
      return Quota("web-\(slot)", "Gemini Web", "账号槽位 \(slot)" + pro, result)
    }
    throw failure
  }
  public static func manager(_ url: URL, alias: String) throws -> Quota {
    struct Snapshot: Decodable {
      struct Group: Decodable {
        struct Item: Decodable {
          let remaining_fraction: Double?
          let reset_time, window, bucket_id: String?
        }
        let name, display_name: String?
        let buckets: [Item]
      }
      struct Body: Decodable {
        let last_updated: Double
        let quota_groups: [Group]
        let is_forbidden: Bool?
      }
      let id: String
      let quota: Body
    }
    let s = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
    guard s.id == url.deletingPathExtension().lastPathComponent, s.quota.is_forbidden != true else {
      throw DataIssue.denied
    }
    var result = [Bucket]()
    for g in s.quota.quota_groups {
      for b in g.buckets {
        guard let f = b.remaining_fraction, (0...1).contains(f) else { continue }
        let raw = (g.name ?? g.display_name ?? "").lowercased()
        let name =
          raw.contains("gemini")
          ? "Gemini"
          : raw.contains("claude") || raw.contains("gpt") || raw.contains("third")
            ? "Claude / GPT" : "AGY"
        let window = b.window == "5h" || b.bucket_id?.hasSuffix("-5h") == true ? "5 小时" : "每周"
        result.append(Bucket(name + " · " + window, f * 100, quotaDate(b.reset_time)))
      }
    }
    guard !result.isEmpty else { throw DataIssue.format }
    let t = s.quota.last_updated
    let id = Data(SHA256.hash(data: Data(s.id.utf8))).base64EncodedString()
    return Quota(
      "manager-" + id, "Antigravity", alias + " · Manager 快照", result,
      time: Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t))
  }
}

extension AdditionalQuota {
  // Optional, sanitized snapshots exported by the existing local dashboard.
  public static func webCache(_ url: URL) throws -> [Quota] {
    struct Cached: Decodable {
      struct Account: Decodable {
        struct Window: Decodable {
          let id: String
          let remainingPercent: Double
          let resetsAt: String?
        }
        let observedAt: String
        let windows: [Window]
      }
      let accounts: [String: Account]
    }
    let file = try JSONDecoder().decode(Cached.self, from: Data(contentsOf: url))
    let result: [Quota] = file.accounts.keys.sorted().enumerated().compactMap { index, key in
      guard let a = file.accounts[key], let time = quotaDate(a.observedAt) else { return nil }
      let buckets: [Bucket] = a.windows.compactMap { b in
        guard ["gemini-web-5h", "gemini-web-weekly"].contains(b.id),
          (0...100).contains(b.remainingPercent)
        else { return nil }
        return Bucket(b.id.hasSuffix("5h") ? "5h" : "7d", b.remainingPercent, quotaDate(b.resetsAt))
      }
      guard !buckets.isEmpty else { return nil }
      let label = key.contains("@") ? "账号 \(index+1)" : String(key.prefix(24))
      return Quota(
        "cache-" + Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString(), "Gemini Web",
        label + " · Web 快照", buckets, time: time)
    }
    guard !result.isEmpty else { throw DataIssue.format }
    return result
  }
}

public enum Attribution {
  fileprivate struct Evidence: Sendable {
    var identities = Set<String>()
    var sessions = Set<String>()
    var complete = true
  }

  // Only retain hashed identities and UUIDs. Re-resolve conflicts, profiles,
  // config labels and the current conversation list on every call.
  public actor Index {
    private var cache = [SHA256.Digest: Evidence]()
    public init() {}

    public func hints(
      home: URL, config: URL, extraHomes: [URL] = [], force: Bool = false
    ) throws -> [String: String] {
      if force { cache.removeAll() }
      return try Attribution.hints(home: home, config: config, extraHomes: extraHomes, cache: &cache)
    }
  }

  /// Derive hints only from unambiguous log files. Never persist raw log text or email.
  public static func hints(
    home: URL, config: URL, extraHomes: [URL] = []
  ) throws -> [String: String] {
    var cache = [SHA256.Digest: Evidence]()
    return try hints(home: home, config: config, extraHomes: extraHomes, cache: &cache)
  }

  private static func hints(
    home: URL, config: URL, extraHomes: [URL], cache: inout [SHA256.Digest: Evidence]
  ) throws -> [String: String] {
    var next = [SHA256.Digest: Evidence]()
    defer { cache = next }
    struct Mapping: Decodable {
      struct Account: Decodable {
        let emailHash, t3ProviderId: String?
        let label: String
      }
      let antigravityAccounts: [Account]?
    }
    let config = try JSONDecoder().decode(Mapping.self, from: Data(contentsOf: config))
    var aliases = [String: Set<String>]()
    var providers = [String: Set<String>]()
    for a in config.antigravityAccounts ?? [] where LocalConfig.safe(a.label) != nil {
      if let provider = a.t3ProviderId {
        let key = LocalConfig.digest(provider)
        providers[key, default: []].insert(a.label)
        aliases["profile:" + key] = providers[key]
      }
      if let key = a.emailHash, !a.label.isEmpty {
        aliases[key.lowercased(), default: []].insert(a.label)
      }
    }
    guard !aliases.isEmpty else { return [:] }
    let auth = try NSRegularExpression(
      pattern: #"(?:applyAuthResult:\s*email=|authenticated successfully as\s+)([^\s,]+)"#,
      options: .caseInsensitive)
    let uuid = try NSRegularExpression(
      pattern: #"[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"#, options: .caseInsensitive)
    let fm = FileManager.default
    var found = [String: Set<String>]()
    let system = LocalConfig.identity(
      home.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))
    let roots: [(URL, Bool)] = [(home, false)] + extraHomes.map { ($0, true) }
    for (baseHome, isRemote) in roots {
      let root = baseHome.appendingPathComponent(".t3/userdata/providers/antigravity")
      for profile in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
        let dir = profile.appendingPathComponent("antigravity-acp")
        guard
          let dbs = try? fm.contentsOfDirectory(
            at: dir.appendingPathComponent("conversations"), includingPropertiesForKeys: nil)
        else { continue }
        let logs =
          (try? fm.contentsOfDirectory(
            at: dir.appendingPathComponent("log"), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let ids = Set(
          dbs.filter { $0.pathExtension == "db" }.map {
            $0.deletingPathExtension().lastPathComponent.lowercased()
          })
        var local = [String: Set<String>]()
        for log in logs where log.pathExtension == "log" {
          guard let size = try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size < 16 * 1024 * 1024,
            let data = try? Data(contentsOf: log)
          else { continue }
          let digest = SHA256.hash(data: data)
          let evidence = cache[digest] ?? autoreleasepool {
            let text = String(decoding: data, as: UTF8.self)
            let range = NSRange(text.startIndex..., in: text)
            var result = Evidence()
            auth.enumerateMatches(in: text, range: range) { match, _, _ in
              guard let match, let r = Range(match.range(at: 1), in: text) else { return }
              result.identities.insert(LocalConfig.digest(text[r].lowercased()))
            }
            if !result.identities.isEmpty {
              uuid.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match, let r = Range(match.range, in: text) else { return }
                let id = text[r].lowercased()
                if result.sessions.count < 64 || ids.contains(id) {
                  result.sessions.insert(id)
                } else {
                  result.complete = false
                }
              }
            }
            return result
          }
          if evidence.complete && next.count < 256 && evidence.sessions.count <= 64
            && evidence.identities.count <= 8
          {
            next[digest] = evidence
          }
          for id in evidence.sessions where ids.contains(id) {
            local[id, default: []].formUnion(evidence.identities)
          }
        }
        // For remote mirrors we never copy OAuth tokens and never guess from local Mac's
        // system login or profile name; only unambiguous remote log auth lines are used.
        let fallback: String? = isRemote
          ? nil
          : (LocalConfig.identity(dir.appendingPathComponent("antigravity-oauth-token"))
            ?? system ?? "profile:" + profile.lastPathComponent)
        for id in ids {
          if let logIds = local[id] {
            found[id, default: []].formUnion(logIds)
          } else if let fallback {
            found[id, default: []].insert(fallback)
          }
        }
      }
    }
    return found.compactMapValues { ids in
      guard ids.count == 1, let id = ids.first, let labels = aliases[id], labels.count == 1 else {
        return nil
      }
      return labels.first
    }
  }
}

extension AdditionalQuota {
  public static func manualHeader(_ input: String) throws -> String {
    guard input.utf8.count < 32768, input.utf8.allSatisfy({ (32...126).contains($0) }) else {
      throw DataIssue.format
    }
    let fields = input.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
    guard !fields.isEmpty,
      fields.allSatisfy({
        $0.range(of: #"^[A-Za-z0-9_.-]+=[^\s;]*$"#, options: .regularExpression) != nil
      })
    else { throw DataIssue.format }
    return fields.joined(separator: "; ")
  }

  public static func checkStatus(_ status: Int) throws {
    switch status {
    case 200...299: return
    case 300...399, 401: throw DataIssue.login
    case 403: throw DataIssue.denied
    case 429: throw LiveQuotaError.rateLimited("Gemini Web")
    default: throw DataIssue.offline
    }
  }

  public static func manualGemini(slot: Int, header: String) async throws -> Quota {
    var request = URLRequest(url: try geminiURL(slot: slot), timeoutInterval: 15)
    request.setValue(try manualHeader(header), forHTTPHeaderField: "Cookie")
    request.setValue("https://gemini.google.com/u/\(slot)/usage", forHTTPHeaderField: "Referer")
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.urlCredentialStorage = nil
    let session = URLSession(
      configuration: config, delegate: BalanceRedirectPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    try checkStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
    return try gemini(String(decoding: data, as: UTF8.self), slot: slot)
  }
}

public struct OpenCodexFallback: Sendable {
  public static let tag = "OpenCodex 降级"
  public let port: Int
  public let codex, deepSeek: Quota?

  public static func fetch(home: URL, enabled: Bool, manual: Bool) async -> Self? {
    await fetch(home: home, enabled: enabled, manual: manual, get: request)
  }

  private static func request(_ request: URLRequest) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 5
    let session = URLSession(
      configuration: config, delegate: BalanceRedirectPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
    else { throw DataIssue.offline }
    return data
  }

  static func fetch(
    home: URL, enabled: Bool, manual: Bool,
    get: @Sendable (URLRequest) async throws -> Data
  ) async -> Self? {
    guard enabled, !Task.isCancelled else { return nil }
    let dir = home.appendingPathComponent(".opencodex")
    guard let raw = LocalConfig.read(dir.appendingPathComponent("runtime-port.json"))?["port"],
      CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
      let port = Int(String(describing: raw)), (1...65535).contains(port),
      let token = try? String(
        contentsOf: dir.appendingPathComponent("admin-api-token"), encoding: .utf8
      )
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) })
    else { return nil }

    func read(_ path: String) async throws -> Data {
      try Task.checkCancellation()
      var req = URLRequest(
        url: URL(string: "http://127.0.0.1:\(port)/api/" + path)!, timeoutInterval: 4)
      req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      req.setValue("application/json", forHTTPHeaderField: "Accept")
      return try await get(req)
    }
    if manual { _ = try? await read("provider-quotas?refresh=1") }
    guard let data = try? await read("quota-pool"),
      let pool = try? JSONSerialization.jsonObject(with: data) as? Record,
      let providers = pool["providers"] as? [Record]
    else { return nil }
    return parse(providers, generated: date(pool["generatedAt"]), port: port, token: token)
  }

  private static func date(_ value: Any?) -> Date? {
    if let n = value as? Double { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
    return quotaDate(value)
  }

  private static func parse(_ providers: [Record], generated: Date?, port: Int, token: String)
    -> Self
  {
    func provider(_ name: String) -> Record {
      providers.first { $0["provider"] as? String == name } ?? [:]
    }
    func pooled(_ record: Record) -> [Record] {
      (record["pooled"] as? Record)?["windows"] as? [Record] ?? []
    }
    func quota(
      _ id: String, _ title: String, _ detail: String, _ buckets: [Bucket], _ dates: [Date]
    ) -> Quota {
      let time = dates.max() ?? generated ?? Date()
      return Quota(
        id, title, detail, buckets, time: time, sourceTag: tag,
        isStale: time.timeIntervalSinceNow < -1800)
    }
    let ai = provider("openai")
    let account = (ai["accounts"] as? [Record])?.first ?? [:]
    var windows = pooled(ai)
    if windows.isEmpty { windows = account["windows"] as? [Record] ?? [] }
    var dates = [Date]()
    var buckets = [String: Bucket]()
    for w in windows {
      let kind = (w["kind"] as? String)?.lowercased()
      let id = (w["id"] as? String)?.lowercased()
      let name: String
      if kind == "burst_5h" || id == "5h" {
        name = "5 小时"
      } else if kind == "weekly" || id == "weekly" || id == "7d" {
        name = "每周"
      } else {
        continue
      }
      guard let raw = w["usedPercent"], CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
        let used = Double(String(describing: raw)), used.isFinite
      else { continue }
      buckets[name] = Bucket(name, min(100, max(0, 100 - used)), date(w["resetsAt"]))
      if let time = date(w["observedAt"]) ?? generated { dates.append(time) }
    }
    let plan = LocalConfig.sanitizeAlias(account["plan"] as? String ?? "").flatMap {
      $0.localizedCaseInsensitiveContains(token) ? nil : LiveQuotaSupport.formatPlan($0)
    }
    let ordered = ["5 小时", "每周"].compactMap { buckets[$0] }
    let codex = ordered.isEmpty ? nil : quota("codex", "Codex", plan ?? "", ordered, dates)

    dates.removeAll()
    var amounts = [String]()
    var available = false
    for w in pooled(provider("deepseek")) {
      guard let label = (w["label"] ?? w["id"]) as? String,
        let m = label.uppercased().wholeMatch(
          of: /(?:CUSTOM:)?API BALANCE\s*\(\s*(¥|￥|CNY|USD|\$)\s*(-?[0-9]+(?:\.[0-9]+)?)\s*\)/),
        let amount = Double(m.2), amount.isFinite
      else { continue }
      let currency = m.1 == "$" || m.1 == "USD" ? "USD" : "CNY"
      amounts.append("\(currency) \(m.2)")
      available = available || amount > 0
      if let time = date(w["observedAt"]) ?? generated { dates.append(time) }
    }
    let detail = ([available ? "可用" : "余额不足"] + amounts).joined(separator: " · ")
    let deepSeek = amounts.isEmpty ? nil : quota("deepseek", "DeepSeek", detail, [], dates)
    return Self(port: port, codex: codex, deepSeek: deepSeek)
  }
}
