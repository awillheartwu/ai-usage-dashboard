import Foundation

public struct Event: Codable, Sendable, Identifiable, Equatable {
  public var id: String
  public var time: Date
  public var provider: String
  public var model: String
  public var session: String
  public var input: Int
  public var cached: Int?
  public var output: Int
  public var write: Int? = nil
  public var reasoning: Int? = nil
  public var account: String? = nil
  public var duration: Int? = nil
  public var first: Int? = nil
  public var status: Int? = nil
  public var source: String = "native"
  public var cost: Double? = nil
  public var currency: String? = nil
  public var host: String? = nil

  public static let localHostFilter = "__local__"
}
public struct Cursor: Codable, Sendable {
  public var offset: Int64 = 0
  public var state: String = ""
  public init() {}
}
public enum TimeRange: String, Codable, Sendable, CaseIterable, Identifiable {
  case hour1 = "1h"
  case hour5 = "5h"
  case day1 = "1d"
  case day7 = "7d"
  case day30 = "30d"
  case all = "all"
  case custom = "custom"

  public var id: Self { self }

  public var label: String {
    switch self {
    case .hour1: "1小时"
    case .hour5: "5小时"
    case .day1: "今日"
    case .day7: "7天"
    case .day30: "30天"
    case .all: "全部"
    case .custom: "自定义"
    }
  }

  public func bounds(now: Date = Date(), customStart: Date, customEnd: Date) -> (Date, Date) {
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)
    let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
    switch self {
    case .hour1:
      return (now.addingTimeInterval(-3600), now.addingTimeInterval(60))
    case .hour5:
      return (now.addingTimeInterval(-5 * 3600), now.addingTimeInterval(60))
    case .day1:
      return (startOfToday, endOfToday)
    case .day7:
      return (cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday, endOfToday)
    case .day30:
      return (cal.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday, endOfToday)
    case .all:
      return (.distantPast, endOfToday)
    case .custom:
      let s = cal.startOfDay(for: min(customStart, customEnd))
      let e = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(customStart, customEnd))) ?? endOfToday
      return (s, e)
    }
  }
}

public enum DisplayCurrency: String, Codable, Sendable, CaseIterable, Identifiable {
  case usd = "USD"
  case cny = "CNY"

  public var id: Self { self }

  public var label: String {
    switch self {
    case .usd: "$ USD"
    case .cny: "¥ 人民币"
    }
  }

  public var symbol: String {
    switch self {
    case .usd: "$"
    case .cny: "¥"
    }
  }
}

public enum RetentionPeriod: Int, Codable, Sendable, CaseIterable, Identifiable {
  case days90 = 90
  case days180 = 180
  case days365 = 365
  case forever = 0

  public var id: Int { rawValue }

  public var label: String {
    switch self {
    case .days90: "90 天"
    case .days180: "180 天"
    case .days365: "365 天"
    case .forever: "永久保留"
    }
  }
}

public enum UIScale: String, Codable, Sendable, CaseIterable, Identifiable {
  case standard = "standard"
  case comfortable = "comfortable"

  public var id: Self { self }

  public var label: String {
    switch self {
    case .standard: "标准 (macOS)"
    case .comfortable: "舒适大号 (4K)"
    }
  }

  public var factor: Double {
    switch self {
    case .standard: 1.0
    case .comfortable: 1.15
    }
  }
}

public enum MenuBarDisplayMode: Int, Codable, Sendable, CaseIterable, Identifiable {
  case multiProvider = 0
  case singleText = 1
  case iconsOnly = 2

  public var id: Self { self }

  public var label: String {
    switch self {
    case .multiProvider: "多供应商并行"
    case .singleText: "单源数值"
    case .iconsOnly: "极简图标"
    }
  }
}

public enum GeminiWebMode: String, Codable, Sendable, CaseIterable, Identifiable {
  case chromeAuto = "chrome"
  case manualCookie = "manual"
  case webKitFallback = "webkit"

  public var id: Self { self }

  public var label: String {
    switch self {
    case .chromeAuto: "Chrome 自动"
    case .manualCookie: "手动 Cookie"
    case .webKitFallback: "WebKit 备选"
    }
  }
}

public enum RequestSortKey: String, Codable, Sendable, CaseIterable, Identifiable {
  case time
  case input
  case hitRate
  case duration

  public var id: Self { self }
}

public struct QuotaHistorySample: Codable, Sendable, Equatable {
  public var time: Date
  public var remaining: Double

  public init(time: Date, remaining: Double) {
    self.time = time
    self.remaining = remaining
  }
}

public enum BurnRateCalculator {
  public static func estimate(
    samples: [QuotaHistorySample], currentRemaining: Double, now: Date = Date()
  ) -> (ratePerHour: Double, depletion: Date?)? {
    let ordered = samples.sorted { $0.time < $1.time }
    guard ordered.count >= 2 else { return nil }
    // Walk backward to stop before any quota reset (remaining jumped up significantly).
    var segmentStart = ordered.count - 1
    while segmentStart > 0 {
      if ordered[segmentStart].remaining > ordered[segmentStart - 1].remaining + 1.0 {
        break
      }
      segmentStart -= 1
    }
    let first = ordered[segmentStart]
    let last = ordered[ordered.count - 1]
    let hours = last.time.timeIntervalSince(first.time) / 3600.0
    let drop = first.remaining - last.remaining
    guard hours >= 1.0 / 60.0, drop >= 0.5 else { return nil }
    let rate = drop / hours
    guard rate >= 0.1 else { return nil }
    let remaining = max(0, currentRemaining)
    let secondsLeft = (remaining / rate) * 3600.0
    let eta = remaining > 0 ? now.addingTimeInterval(secondsLeft) : now
    return (rate, eta)
  }
}

public struct Bucket: Codable, Sendable, Equatable {
  public var name: String
  public var remaining: Double
  public var reset: Date?
  public var burnRatePerHour: Double? = nil
  public var estimatedDepletion: Date? = nil

  enum CodingKeys: String, CodingKey {
    case name, remaining, reset, burnRatePerHour, estimatedDepletion
  }

  public init(
    _ name: String, _ remaining: Double, _ reset: Date? = nil,
    burnRatePerHour: Double? = nil, estimatedDepletion: Date? = nil
  ) {
    self.name = name
    self.remaining = remaining
    self.reset = reset
    self.burnRatePerHour = burnRatePerHour
    self.estimatedDepletion = estimatedDepletion
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    remaining = try c.decode(Double.self, forKey: .remaining)
    reset = try c.decodeIfPresent(Date.self, forKey: .reset)
    burnRatePerHour = try c.decodeIfPresent(Double.self, forKey: .burnRatePerHour)
    estimatedDepletion = try c.decodeIfPresent(Date.self, forKey: .estimatedDepletion)
  }
}

public struct Quota: Codable, Sendable, Identifiable, Equatable {
  public var id: String
  public var title: String
  public var detail: String
  public var buckets: [Bucket]
  public var time: Date
  public var sourceTag: String? = nil
  public var accountId: String? = nil
  public var accountLabel: String? = nil
  public var isStale: Bool = false

  enum CodingKeys: String, CodingKey {
    case id, title, detail, buckets, time, sourceTag, accountId, accountLabel, isStale
  }

  public init(
    _ id: String, _ title: String, _ detail: String, _ buckets: [Bucket], time: Date = Date(),
    sourceTag: String? = nil, accountId: String? = nil, accountLabel: String? = nil,
    isStale: Bool = false
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.buckets = buckets
    self.time = time
    self.sourceTag = sourceTag
    self.accountId = accountId
    self.accountLabel = accountLabel
    self.isStale = isStale
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    detail = try c.decode(String.self, forKey: .detail)
    buckets = try c.decode([Bucket].self, forKey: .buckets)
    time = try c.decode(Date.self, forKey: .time)
    sourceTag = try c.decodeIfPresent(String.self, forKey: .sourceTag)
    accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
    accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
    isStale = try c.decodeIfPresent(Bool.self, forKey: .isStale) ?? false
  }
}

extension Event {
  public static func sample(index: Int) -> Event {
    var e = Event(
      id: "preview-\(index)", time: Date(), provider: index % 2 == 0 ? "Codex" : "Antigravity",
      model: index % 2 == 0 ? "GPT" : "Gemini", session: "Preview", input: 3000 + index * 83,
      cached: 2600, output: 220)
    e.first = 470
    e.duration = 4600
    e.source = "preview"
    return e
  }
}

public enum WidgetSnapshotFile {
  public static func url() -> URL? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "UsageGroup") as? String else {
      return nil
    }
    if !group.isEmpty {
      guard group.hasPrefix("group.") else { return nil }
      return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
        .appendingPathComponent("snapshot.json")
    }
    // The extension's NSHomeDirectory points inside its sandbox, not the user's home.
    guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
    return URL(fileURLWithPath: String(cString: home))
      .appendingPathComponent("Library/Application Support/AIUsage/Widget/snapshot.json")
  }

  public static func write(_ data: Data, to file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try data.write(to: file, options: .atomic)
  }
}
