import Foundation

public enum QuotaWindowScale: String, Codable, Sendable, CaseIterable, Identifiable {
  case weekly
  case fiveHour

  public var id: Self { self }
  public var label: String { self == .weekly ? "按周" : "5 小时" }
  public var shortLabel: String { self == .weekly ? "7d" : "5h" }
  public var windowDuration: TimeInterval { self == .weekly ? 7 * 86400 : 5 * 3600 }
  public var stepInterval: TimeInterval { self == .weekly ? 7 * 86400 : 6 * 3600 }
}

public enum QuotaWindowSpan: String, Codable, Sendable, CaseIterable, Identifiable {
  case oneWeek = "1w"
  case twoWeeks = "2w"
  case threeWeeks = "3w"
  case fourWeeks = "4w"
  case twelveHours = "12h"
  case oneDay = "1d"
  case twoDays = "2d"
  case threeDays = "3d"

  public var id: Self { self }

  public static func options(for scale: QuotaWindowScale) -> [QuotaWindowSpan] {
    switch scale {
    case .weekly: [.oneWeek, .twoWeeks, .threeWeeks, .fourWeeks]
    case .fiveHour: [.twelveHours, .oneDay, .twoDays, .threeDays]
    }
  }

  public static func defaultSpan(for scale: QuotaWindowScale) -> QuotaWindowSpan {
    switch scale {
    case .weekly: .twoWeeks
    case .fiveHour: .threeDays
    }
  }

  public var scale: QuotaWindowScale {
    switch self {
    case .oneWeek, .twoWeeks, .threeWeeks, .fourWeeks: .weekly
    case .twelveHours, .oneDay, .twoDays, .threeDays: .fiveHour
    }
  }

  public var label: String {
    switch self {
    case .oneWeek: "1 周"
    case .twoWeeks: "2 周"
    case .threeWeeks: "3 周"
    case .fourWeeks: "4 周"
    case .twelveHours: "12 小时"
    case .oneDay: "1 天"
    case .twoDays: "2 天"
    case .threeDays: "3 天"
    }
  }

  public var shortRangeLabel: String {
    switch self {
    case .oneWeek: "一周"
    case .twoWeeks: "两周"
    case .threeWeeks: "三周"
    case .fourWeeks: "四周"
    case .twelveHours: "12 小时"
    case .oneDay: "一天"
    case .twoDays: "两天"
    case .threeDays: "三天"
    }
  }

  public var dayCount: Int {
    switch self {
    case .oneWeek: 7
    case .twoWeeks: 14
    case .threeWeeks: 21
    case .fourWeeks: 28
    case .twelveHours: 0
    case .oneDay: 1
    case .twoDays: 2
    case .threeDays: 3
    }
  }

  public var hourCount: Int {
    switch self {
    case .twelveHours: 12
    case .oneDay: 24
    case .twoDays: 48
    case .threeDays: 72
    case .oneWeek: 7 * 24
    case .twoWeeks: 14 * 24
    case .threeWeeks: 21 * 24
    case .fourWeeks: 28 * 24
    }
  }

  /// Major header/grid tick interval in hours for `.fiveHour` spans.
  public var tickStepHours: Int {
    switch self {
    case .twelveHours: 1
    case .oneDay: 3
    case .twoDays: 6
    case .threeDays: 6
    default: 24
    }
  }
}

public enum QuotaWindowState: String, Sendable, Equatable {
  case active
  case idleFull
  case unknownReset
  case expiredPendingRefresh
}

public enum QuotaWindowCycleKind: String, Sendable, Equatable {
  case past
  case current
  case future
}

public struct QuotaWindowCycleSegment: Sendable, Equatable, Identifiable {
  public var id: Int
  public var kind: QuotaWindowCycleKind
  public var start: Date
  public var end: Date

  public init(id: Int, kind: QuotaWindowCycleKind, start: Date, end: Date) {
    self.id = id
    self.kind = kind
    self.start = start
    self.end = end
  }
}

public struct QuotaWindowBadge: Sendable, Equatable, Identifiable {
  public var id: String { label }
  public var label: String
  public var remaining: Double
  public var isPrimary: Bool

  public init(label: String, remaining: Double, isPrimary: Bool = false) {
    self.label = label
    self.remaining = remaining
    self.isPrimary = isPrimary
  }
}

public struct QuotaWindowRow: Sendable, Equatable, Identifiable {
  public var id: String
  public var quotaId: String
  public var providerKey: String
  public var title: String
  public var subtitle: String?
  public var sourceTag: String?
  public var observedAt: Date
  public var isStale: Bool
  public var scale: QuotaWindowScale
  public var state: QuotaWindowState
  public var remaining: Double
  public var windowStart: Date?
  public var resetAt: Date?
  public var nextResetAt: Date?
  public var secondNextResetAt: Date?
  public var burnRatePerHour: Double?
  public var estimatedDepletion: Date?
  public var companionBadges: [QuotaWindowBadge]

  public var isAgyClaudePool: Bool {
    providerKey == "agy" && id.hasSuffix("|claude")
  }

  /// Generates all past (`.past`), current (`.current`), and upcoming (`.future`) window cycles
  /// intersecting `[axisStart, axisEnd]` for rendering continuous Gantt tracks across any time span.
  public func cycleSegments(in axisStart: Date, to axisEnd: Date) -> [QuotaWindowCycleSegment] {
    guard state == .active, let start = windowStart, let reset = resetAt else { return [] }
    let duration = scale.windowDuration
    guard duration > 0, axisEnd > axisStart else { return [] }
    let minK = Int(floor(axisStart.timeIntervalSince(reset) / duration))
    let maxK = Int(ceil(axisEnd.timeIntervalSince(start) / duration))
    let lo = max(minK, -32)
    let hi = min(maxK, 32)
    guard lo <= hi else { return [] }
    var segments: [QuotaWindowCycleSegment] = []
    for k in lo...hi {
      let segStart = start.addingTimeInterval(Double(k) * duration)
      let segEnd = reset.addingTimeInterval(Double(k) * duration)
      guard segEnd > axisStart && segStart < axisEnd else { continue }
      let kind: QuotaWindowCycleKind = k < 0 ? .past : (k == 0 ? .current : .future)
      segments.append(QuotaWindowCycleSegment(id: k, kind: kind, start: segStart, end: segEnd))
    }
    return segments
  }
}

public struct QuotaWindowRecommendation: Sendable, Equatable {
  public var rowId: String
  public var title: String
  public var subtitle: String?
  public var remaining: Double
  public var resetAt: Date
  public var hoursUntilReset: Double
}

public struct QuotaWindowTimeline: Sendable, Equatable {
  public var scale: QuotaWindowScale
  public var span: QuotaWindowSpan
  public var axisStart: Date
  public var axisEnd: Date
  public var now: Date
  public var tickDates: [Date]
  public var allRows: [QuotaWindowRow]
  public var rows: [QuotaWindowRow]
  public var recommendation: QuotaWindowRecommendation?

  public func fraction(for date: Date) -> Double {
    let duration = axisEnd.timeIntervalSince(axisStart)
    return duration > 0 ? date.timeIntervalSince(axisStart) / duration : 0
  }
}

public enum QuotaWindowTimelineBuilder {
  public static func build(
    quotas: [Quota], scale: QuotaWindowScale, span: QuotaWindowSpan? = nil,
    pageOffset: Int = 0, hiddenRowIds: Set<String> = [], hideAgyClaudePool: Bool = false,
    now: Date = Date(), calendar: Calendar = .current
  ) -> QuotaWindowTimeline {
    let effectiveSpan: QuotaWindowSpan = {
      if let span, span.scale == scale { return span }
      return QuotaWindowSpan.defaultSpan(for: scale)
    }()

    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone

    let start: Date
    let end: Date
    let ticks: [Date]
    switch scale {
    case .weekly:
      let today = gregorian.startOfDay(for: now)
      let daysSinceSunday = gregorian.component(.weekday, from: today) - 1
      let sunday = gregorian.date(byAdding: .day, value: -daysSinceSunday, to: today) ?? today
      start = gregorian.date(byAdding: .weekOfYear, value: pageOffset, to: sunday) ?? sunday
      let days = max(7, effectiveSpan.dayCount)
      end = gregorian.date(byAdding: .day, value: days, to: start) ?? start
      ticks = (0..<days).compactMap { gregorian.date(byAdding: .day, value: $0, to: start) }
    case .fiveHour:
      if effectiveSpan == .twelveHours {
        let hour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        start = hour.addingTimeInterval(Double(pageOffset) * scale.stepInterval - 3 * 3600)
        end = start.addingTimeInterval(12 * 3600)
        ticks = (0...12).map { start.addingTimeInterval(Double($0) * 3600) }
      } else {
        let today = gregorian.startOfDay(for: now)
        let days = max(1, effectiveSpan.dayCount)
        start = gregorian.date(byAdding: .day, value: pageOffset, to: today) ?? today
        end = gregorian.date(byAdding: .day, value: days, to: start) ?? start
        let stepH = max(1, effectiveSpan.tickStepHours)
        var built: [Date] = []
        for dayOffset in 0..<days {
          guard let dayStart = gregorian.date(byAdding: .day, value: dayOffset, to: start) else {
            continue
          }
          var hour = 0
          while hour < 24 {
            if let tick = gregorian.date(byAdding: .hour, value: hour, to: dayStart), tick < end {
              built.append(tick)
            }
            hour += stepH
          }
        }
        ticks = built
      }
    }

    let visible = quotas.filter { $0.id != "deepseek" && !$0.buckets.isEmpty }
    let multipleClaude = visible.filter { providerKey($0.id) == "claude" }.count > 1
    var counts: [String: Int] = [:]
    var allRows: [QuotaWindowRow] = []
    for quota in visible {
      let key = providerKey(quota.id)
      counts[key, default: 0] += 1
      let index = counts[key, default: 0]
      let label = displayLabel(quota, key: key, index: index)
      let title: String
      switch key {
      case "codex": title = "Codex"
      case "claude": title = multipleClaude ? "Claude · \(label)" : "Claude Code"
      case "gemini": title = "Gemini · \(label)"
      case "agy": title = "Antigravity · \(label)"
      default: title = quota.title
      }

      func append(_ buckets: [Bucket], suffix: String = "", subtitle: String?) {
        allRows.append(makeRow(
          quota, buckets: buckets, id: quota.id + suffix, key: key, title: title,
          subtitle: subtitle, scale: scale, now: now))
      }
      if key == "agy" {
        let gemini = quota.buckets.filter { $0.name.lowercased().contains("gemini") }
        let claude = quota.buckets.filter {
          let name = $0.name.lowercased()
          return name.contains("claude") || name.contains("gpt") || name.contains("third")
        }
        if !gemini.isEmpty && !claude.isEmpty {
          append(gemini, suffix: "|gemini", subtitle: "Gemini 模型")
          append(claude, suffix: "|claude", subtitle: "Claude / GPT")
          continue
        }
      }
      append(quota.buckets, subtitle: key == "agy" ? nil : plan(quota.detail))
    }

    let shownRows = allRows.filter { row in
      if hiddenRowIds.contains(row.id) { return false }
      if hideAgyClaudePool && row.isAgyClaudePool { return false }
      return true
    }

    return QuotaWindowTimeline(
      scale: scale, span: effectiveSpan, axisStart: start, axisEnd: end, now: now,
      tickDates: ticks, allRows: allRows, rows: shownRows,
      recommendation: recommend(shownRows, now: now))
  }

  private static func providerKey(_ id: String) -> String {
    if id == "codex" || id.hasPrefix("codex-") { return "codex" }
    if id == "claude" || id.hasPrefix("claude-") { return "claude" }
    if id == "agy" || id.hasPrefix("agy-") || id.hasPrefix("manager-") { return "agy" }
    if id == "gemini" || id == "web" || id.hasPrefix("web-") || id.hasPrefix("cache-") {
      return "gemini"
    }
    return "other"
  }

  private static func displayLabel(_ quota: Quota, key: String, index: Int) -> String {
    func label(_ raw: String?) -> String? {
      guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty, !value.contains("@"), !value.contains("/")
      else { return nil }
      return value
    }
    if let explicit = label(quota.accountLabel) { return explicit }
    if quota.id == "agy" || quota.id == "claude" { return "主号" }
    let prefix = label(quota.detail.components(separatedBy: "·").first)
    if key == "agy", let prefix { return prefix }
    if key == "gemini" {
      if quota.id.hasPrefix("web-"), let slot = Int(quota.id.dropFirst(4)) {
        return slot == 0 ? "主号" : slot == 1 ? "小号" : "账号槽位 \(slot)"
      }
      if prefix == "账号槽位 0" { return "主号" }
      if prefix == "账号槽位 1" { return "小号" }
      if let prefix, plan(prefix) == nil { return prefix }
      return index == 1 ? "主号" : "小号 \(index - 1)"
    }
    return "账号 \(index)"
  }

  private static func plan(_ detail: String) -> String? {
    let parts = detail.lowercased().split { !$0.isLetter && !$0.isNumber }
    let plans = ["Plus", "Pro", "Team", "Enterprise", "Ultra", "Free", "Business", "Max"]
    for i in parts.indices.reversed() {
      if let match = plans.first(where: { $0.lowercased() == parts[i] }) {
        if match == "Max", i + 1 < parts.count, ["5x", "20x"].contains(parts[i + 1]) {
          return "Max " + parts[i + 1]
        }
        return match
      }
    }
    return nil
  }

  private static func makeRow(
    _ quota: Quota, buckets: [Bucket], id: String, key: String, title: String,
    subtitle: String?, scale: QuotaWindowScale, now: Date
  ) -> QuotaWindowRow {
    let kinds = buckets.map { QuotaWindowKind.classify($0.name) }
    let models = buckets.map { bucket in
      ["Opus", "Sonnet"].first { bucket.name.localizedCaseInsensitiveContains($0) }
    }
    let shorts = kinds.indices.filter { kinds[$0] == .short5h }
    let weeks = kinds.indices.filter { kinds[$0] == .weekly7d }
    let others = kinds.indices.filter { kinds[$0] == .other }
    let selected = scale == .weekly
      ? (weeks.first { models[$0] == nil } ?? weeks.first ?? 0)
      : (shorts.first ?? 0)
    let primary = buckets[selected]
    func percent(_ value: Double) -> Double { min(100, max(0, value)) }
    let remaining = percent(primary.remaining)
    let reset = primary.reset
    let state: QuotaWindowState
    if let reset {
      state = reset <= now ? .expiredPendingRefresh : .active
    } else {
      state = remaining >= 99.5 ? .idleFull : .unknownReset
    }

    var occurrences: [String: Int] = [:]
    let badges = (shorts + weeks + others).map { i in
      let base: String
      switch kinds[i] {
      case .short5h: base = "5h"
      case .weekly7d: base = "7d"
      case .other: base = "其他"
      }
      let label = (models[i].map { $0 + " " } ?? "") + base
      occurrences[label, default: 0] += 1
      let count = occurrences[label, default: 0]
      return QuotaWindowBadge(
        label: count == 1 ? label : "\(label) \(count)", remaining: percent(buckets[i].remaining),
        isPrimary: i == selected)
    }
    let duration = scale.windowDuration
    return QuotaWindowRow(
      id: id, quotaId: quota.id, providerKey: key, title: title, subtitle: subtitle,
      sourceTag: quota.sourceTag, observedAt: quota.time, isStale: quota.isStale, scale: scale,
      state: state, remaining: remaining, windowStart: reset?.addingTimeInterval(-duration),
      resetAt: reset, nextResetAt: reset?.addingTimeInterval(duration),
      secondNextResetAt: reset?.addingTimeInterval(2 * duration),
      burnRatePerHour: primary.burnRatePerHour, estimatedDepletion: primary.estimatedDepletion,
      companionBadges: badges)
  }

  private static func recommend(_ rows: [QuotaWindowRow], now: Date) -> QuotaWindowRecommendation? {
    let candidates = rows.compactMap { row -> QuotaWindowRecommendation? in
      guard row.state == .active, row.remaining >= 20, let reset = row.resetAt, reset > now
      else { return nil }
      return QuotaWindowRecommendation(
        rowId: row.id, title: row.title, subtitle: row.subtitle, remaining: row.remaining,
        resetAt: reset, hoursUntilReset: reset.timeIntervalSince(now) / 3600)
    }
    guard candidates.count >= 2 else { return nil }
    return candidates.min { lhs, rhs in
      let a = lhs.remaining / max(1, lhs.hoursUntilReset)
      let b = rhs.remaining / max(1, rhs.hoursUntilReset)
      if a != b { return a > b }
      if lhs.hoursUntilReset != rhs.hoursUntilReset { return lhs.hoursUntilReset < rhs.hoursUntilReset }
      return lhs.rowId < rhs.rowId
    }
  }
}
