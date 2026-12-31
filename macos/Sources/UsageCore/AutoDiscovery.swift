import CryptoKit
import Foundation

public struct LocalConfig: Sendable {
  public struct Account: Sendable {
    public let id, label: String
    let managerHash, ccHash, provider, hash: String?
  }
  public struct ClaudeAccount: Sendable, Equatable {
    public let id, label: String
    public let accountUuidHash, emailHash, ccSwitchLocalIdHash: String?
  }
  public var claudeAccounts = [ClaudeAccount]()
  public let url: URL?
  public var accounts = [Account]()
  public var slots = [Int: Account]()
  public var profile: String?
  public var mode: GeminiWebMode?

  public enum SessionAttributionResult: Equatable, Sendable {
    case cleared
    case assigned(String)
    case rejected
  }

  public static func resolveSessionAttribution(_ raw: String) -> SessionAttributionResult {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .cleared }
    guard let safe = sanitizeAlias(trimmed) else { return .rejected }
    return .assigned(safe)
  }

  public static func sanitizeAlias(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains("@"),
      trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    let lower = trimmed.lowercased()
    if lower.contains("bearer ") || lower.contains("sk-") || lower.contains("cookie:") {
      return nil
    }
    return trimmed
  }
  static func accountHash(_ raw: Any?) -> String? {
    guard let value = raw as? String, value.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return key.isEmpty ? nil : digest(key)
  }
  static func safe(_ raw: Any?) -> String? {
    guard let s = raw as? String, !s.isEmpty, s.count <= 128, !s.contains("@"),
      s.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return s
  }
  static func read(_ url: URL) -> Record? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? Record
  }
  public static func discover(home: URL, custom: URL?) -> LocalConfig {
    let candidates =
      [custom].compactMap { $0 }
      + [
        "projects/ai-usage-dashboard", "ai-usage-dashboard", ".config/ai-usage-dashboard", "",
      ].map { home.appendingPathComponent($0).appendingPathComponent("monitor.config.json") }
    for url in candidates {
      guard let raw = read(url) else { continue }
      var config = LocalConfig(url: url)
      config.profile = safe(raw["geminiWebChromeProfile"])
      config.mode = safe(raw["geminiWebCookieSource"]).flatMap(GeminiWebMode.init(rawValue:))
      func account(_ item: Record) -> Account? {
        guard let id = safe(item["id"]),
          id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
        else { return nil }
        return Account(
          id: id, label: safe(item["label"]) ?? id,
          managerHash: accountHash(item["managerAccountId"]),
          ccHash: accountHash(item["ccSwitchAccountId"]),
          provider: safe(item["t3ProviderId"]), hash: safe(item["emailHash"])?.lowercased())
      }
      func validHash(_ raw: Any?) -> String? {
        guard let s = safe(raw), s.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { return nil }
        return s
      }
      for item in raw["claudeAccounts"] as? [Record] ?? [] {
        guard let a = account(item), Claude.safeName(a.id),
          !config.claudeAccounts.contains(where: { $0.id == a.id }) else { continue }
        config.claudeAccounts.append(ClaudeAccount(
          id: a.id, label: Claude.safeName(a.label) ? a.label : a.id,
          accountUuidHash: validHash(item["accountUuidHash"]), emailHash: validHash(item["emailHash"]),
          ccSwitchLocalIdHash: accountHash(item["ccSwitchLocalId"])))
      }
      for item in raw["antigravityAccounts"] as? [Record] ?? [] {
        if let a = account(item), !config.accounts.contains(where: { $0.id == a.id }) {
          config.accounts.append(a)
        }
      }
      for item in raw["geminiWebAccounts"] as? [Record] ?? [] {
        guard let a = account(item), let index = item["accountIndex"],
          let n = Int(String(describing: index)), (0...9).contains(n),
          config.slots[n] == nil, !config.slots.values.contains(where: { $0.id == a.id })
        else { continue }
        config.slots[n] = a
      }
      return config
    }
    return LocalConfig(url: nil)
  }

  public func snapshots(home: URL, managers: [URL: String]) -> [Quota] {
    let dir = home.appendingPathComponent(".antigravity_tools/accounts")
    let files =
      (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    var result = [Quota]()
    for file in Set(files.filter { $0.pathExtension == "json" }).union(managers.keys).sorted(by: {
      $0.path < $1.path
    }) {
      let id = file.deletingPathExtension().lastPathComponent
      guard let hash = Self.accountHash(id) else { continue }
      let a = accounts.first { $0.managerHash == hash }
      let label = a?.label ?? Self.safe(managers[file]) ?? "账号 \(result.count+1)"
      guard var q = try? AdditionalQuota.manager(file, alias: label) else { continue }
      q.accountId = a?.id ?? q.id
      if let a { q.id = "agy-" + a.id }
      q.accountLabel = label
      q.sourceTag = "AM 快照"
      result.append(q)
    }
    let cc =
      Self.read(home.appendingPathComponent(".cc-switch/agy_accounts.json"))?["accounts"] as? Record
      ?? [:]
    for id in cc.keys.sorted() {
      guard let raw = cc[id] as? Record, raw["requires_reauth"] as? Bool != true,
        let last = raw["last_quota"] as? Record, let t = last["queriedAt"] as? Double,
        let tiers = last["tiers"] as? [Record]
      else { continue }
      let buckets: [Bucket] = tiers.compactMap { tier in
        guard let name = tier["name"] as? String, let used = tier["utilization"] as? Double,
          (0...100).contains(used),
          [
            "agy_gemini_five_hour", "agy_gemini_weekly", "agy_third_party_five_hour",
            "agy_third_party_weekly",
          ].contains(name)
        else { return nil }
        let group = name.contains("gemini") ? "Gemini" : "Claude / GPT"
        return Bucket(
          group + (name.hasSuffix("weekly") ? " · 每周" : " · 5 小时"), 100 - used,
          quotaDate(tier["resetsAt"]))
      }
      guard !buckets.isEmpty else { continue }
      guard let hash = Self.accountHash(id) else { continue }
      let a = accounts.first { $0.ccHash == hash }
      let key = a?.id ?? "cc-" + hash
      result.append(
        Quota(
          "agy-" + key, "Antigravity", "", buckets,
          time: Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t), sourceTag: "CC 缓存",
          accountId: key, accountLabel: a?.label ?? "账号 \(result.count+1)"))
    }
    return result
  }

  static func digest(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  static func identity(_ file: URL) -> String? {
    guard let email = read(file)?["id_token_email"] as? String else { return nil }
    return digest(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
  }
  public func identify(_ live: Quota, snapshots: [Quota], home: URL) -> Quota {
    var q = live
    q.sourceTag = "实时 CLI"

    // 1. Prefer unique cryptographic email-hash identity from standalone OAuth token.
    if let hash = Self.identity(
      home.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))
    {
      let matches = accounts.filter { $0.hash == hash }
      if matches.count == 1, let a = matches.first {
        q.id = "agy-" + a.id
        q.accountId = a.id
        q.accountLabel = a.label
      }
      // Whenever token identity is present, never fall back to weak quota-window similarity.
      return q
    }

    // 2. Weak fallback: quota-window similarity only when cryptographic identity is unavailable.
    var scores = [String: Double]()
    for other in snapshots {
      var score = 0.0
      var count = 0
      for b in live.buckets {
        guard let match = other.buckets.first(where: { $0.name == b.name }) else {
          score += 25
          continue
        }
        count += 1
        score += abs(match.remaining - b.remaining)
        if let x = match.reset, let y = b.reset {
          score += min(30, abs(x.timeIntervalSince(y)) / 900)
        }
      }
      if count > 0, score <= 25 * Double(count) {
        scores[other.id] = min(scores[other.id] ?? .infinity, score)
      }
    }
    let ranked = scores.sorted { $0.value < $1.value }
    if let best = ranked.first, ranked.count == 1 || ranked[1].value - best.value >= 10,
      let match = snapshots.first(where: { $0.id == best.key })
    {
      q.id = match.id
      q.accountId = match.accountId
      q.accountLabel = match.accountLabel
    }
    return q
  }
  public func merged(_ values: [Quota], now: Date = Date()) -> [Quota] {
    var best = [String: Quota]()
    for var q in values where q.time <= now.addingTimeInterval(60) && !q.buckets.isEmpty {
      if let old = best[q.id], old.time >= q.time { continue }
      q.isStale = now.timeIntervalSince(q.time) > 3600
      best[q.id] = q
    }
    let order = accounts.map { "agy-" + $0.id }
    return best.values.sorted {
      (order.firstIndex(of: $0.id) ?? Int.max, $0.id) < (
        order.firstIndex(of: $1.id) ?? Int.max, $1.id
      )
    }
  }
}
