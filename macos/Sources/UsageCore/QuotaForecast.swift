import Foundation

public enum QuotaWindowKind: String, Codable, Sendable, Equatable {
  case short5h
  case weekly7d
  case other

  public static func classify(_ bucketName: String) -> QuotaWindowKind {
    let lower = bucketName.lowercased()
    if lower.contains("5h") || lower.contains("5 小时") || lower.contains("5小时") {
      return .short5h
    }
    if lower.contains("7d") || lower.contains("周") || lower.contains("weekly")
      || lower.contains("7天") || lower.contains("7 天")
    {
      return .weekly7d
    }
    return .other
  }

  public var standardDurationSeconds: TimeInterval {
    switch self {
    case .short5h: 5 * 3600
    case .weekly7d: 7 * 86400
    case .other: 0
    }
  }
}

public enum ForecastConfidence: String, Sendable, Equatable {
  case high
  case medium
  case low

  public var label: String {
    switch self {
    case .high: "高置信"
    case .medium: "中置信"
    case .low: "初步估算"
    }
  }
}

public enum ForecastStatus: String, Sendable, Equatable {
  case exhausted
  case willExhaustBeforeReset
  case tight
  case comfortable
  case steadyNoReset
  case stalePendingRefresh
  case insufficientData

  public var label: String {
    switch self {
    case .exhausted: "已耗尽"
    case .willExhaustBeforeReset: "预计重置前耗尽"
    case .tight: "余量偏紧"
    case .comfortable: "宽裕 · 可撑到重置"
    case .steadyNoReset: "按当前速率消耗"
    case .stalePendingRefresh: "周期已过 · 待刷新"
    case .insufficientData: "数据积累中"
    }
  }
}

public struct ForecastPoint: Sendable, Equatable, Identifiable {
  public var id: String {
    "\(isProjected ? "p" : "h")-\(Int64((time.timeIntervalSince1970 * 1000.0).rounded()))-\(sequence)"
  }
  public var time: Date
  public var remaining: Double
  public var isProjected: Bool
  public var sequence: Int

  public init(time: Date, remaining: Double, isProjected: Bool, sequence: Int = 0) {
    self.time = time
    self.remaining = min(100, max(0, remaining))
    self.isProjected = isProjected
    self.sequence = sequence
  }
}

public struct UsageActivityProfile: Sendable, Equatable {
  public var provider: String
  public var hourlyWeights: [Double]
  public var weekdayFactor: Double
  public var weekendFactor: Double
  public var activeDays: Int

  public init(
    provider: String,
    hourlyWeights: [Double],
    weekdayFactor: Double = 1.0,
    weekendFactor: Double = 1.0,
    activeDays: Int = 0
  ) {
    self.provider = provider
    self.hourlyWeights = hourlyWeights.count == 24 ? hourlyWeights : Array(repeating: 1.0 / 24.0, count: 24)
    self.weekdayFactor = weekdayFactor
    self.weekendFactor = weekendFactor
    self.activeDays = activeDays
  }

  public static func uniform(provider: String = "_all") -> UsageActivityProfile {
    UsageActivityProfile(
      provider: provider,
      hourlyWeights: Array(repeating: 1.0 / 24.0, count: 24),
      weekdayFactor: 1.0,
      weekendFactor: 1.0,
      activeDays: 0
    )
  }

  /// Weighted token proxy (uncached input + 0.1x cached read + 4x output).
  public static func weightedTokens(input: Int, cached: Int?, output: Int) -> Double {
    let read = Double(max(0, min(input, cached ?? 0)))
    let uncached = Double(max(0, input)) - read
    return max(1.0, uncached + read * 0.1 + Double(max(0, output)) * 4.0)
  }

  public struct Accumulator: Sendable {
    public var provider: String
    private var hourSums = Array(repeating: 0.0, count: 24)
    private var dayTotals = [Date: (tokens: Double, isWeekend: Bool)]()

    public init(provider: String) {
      self.provider = provider
    }

    public mutating func add(time: Date, weightedTokens: Double, calendar: Calendar) {
      guard weightedTokens > 0 else { return }
      let comps = calendar.dateComponents([.hour, .weekday], from: time)
      guard let hour = comps.hour, (0..<24).contains(hour) else { return }
      let weekday = comps.weekday ?? 2
      let isWeekend = (weekday == 1 || weekday == 7)
      hourSums[hour] += weightedTokens
      let dayStart = calendar.startOfDay(for: time)
      let prev = dayTotals[dayStart]?.tokens ?? 0
      dayTotals[dayStart] = (prev + weightedTokens, isWeekend)
    }

    public func finalize() -> UsageActivityProfile {
      let total = hourSums.reduce(0, +)
      guard total > 0 else { return .uniform(provider: provider) }

      let activeDays = dayTotals.count
      let priorShare = activeDays >= 7 ? 0.03 : 0.12
      let weights = hourSums.map { sum in
        (1.0 - priorShare) * (sum / total) + priorShare / 24.0
      }
      let norm = weights.reduce(0, +)
      let normalizedWeights = norm > 0 ? weights.map { $0 / norm } : Array(repeating: 1.0 / 24.0, count: 24)

      let weekdayEntries = dayTotals.values.filter { !$0.isWeekend }
      let weekendEntries = dayTotals.values.filter { $0.isWeekend }
      var weekdayFactor = 1.0
      var weekendFactor = 1.0
      if weekdayEntries.count >= 2 && weekendEntries.count >= 1 {
        let wAvg = weekdayEntries.reduce(0.0) { $0 + $1.tokens } / Double(weekdayEntries.count)
        let eAvg = weekendEntries.reduce(0.0) { $0 + $1.tokens } / Double(weekendEntries.count)
        if wAvg > 0 && eAvg > 0 {
          let rawRatio = min(2.2, max(0.35, eAvg / wAvg))
          // Normalize so (5 * weekdayFactor + 2 * weekendFactor) / 7 == 1.0
          let avg = (5.0 + 2.0 * rawRatio) / 7.0
          weekdayFactor = 1.0 / avg
          weekendFactor = rawRatio / avg
        }
      }

      return UsageActivityProfile(
        provider: provider,
        hourlyWeights: normalizedWeights,
        weekdayFactor: weekdayFactor,
        weekendFactor: weekendFactor,
        activeDays: activeDays
      )
    }
  }

  public static func build(
    provider: String,
    samples: [(time: Date, weightedTokens: Double)],
    calendar: Calendar = .current
  ) -> UsageActivityProfile {
    var acc = Accumulator(provider: provider)
    for sample in samples {
      acc.add(time: sample.time, weightedTokens: sample.weightedTokens, calendar: calendar)
    }
    return acc.finalize()
  }
}

public struct QuotaBucketForecast: Sendable, Equatable, Identifiable {
  public var id: String { "\(quotaId)|\(bucketName)" }
  public var quotaId: String
  public var accountId: String?
  public var observedAt: Date
  public var providerTitle: String
  public var accountLabel: String?
  public var bucketName: String
  public var windowKind: QuotaWindowKind
  public var currentRemaining: Double
  public var reset: Date?
  public var status: ForecastStatus
  public var confidence: ForecastConfidence
  public var burnRatePerHour: Double?
  public var burnRatePerDay: Double?
  public var safeBudgetPerHour: Double?
  public var safeBudgetPerDay: Double?
  public var predictedDepletion: Date?
  public var projectedRemainingAtReset: Double?
  public var sampleCount: Int
  public var activeDays: Int
  public var profileSourceLabel: String?
  public var weightedTokensPerPercent: Double?
  public var segmentStart: Date?
  public var segmentDrop: Double
  public var points: [ForecastPoint]
  public var usedPersonalSchedule: Bool
}

public enum QuotaHistoryCompactor {
  public static let retentionSeconds: TimeInterval = 30 * 86400
  public static let fineTierSeconds: TimeInterval = 12 * 3600
  public static let midTierSeconds: TimeInterval = 48 * 3600

  /// Three-tier lossless-horizon compactor:
  /// - Last 12h: fine-grained (min 120s spacing unless >=0.5% change or reset jump)
  /// - 12h–48h: 15-minute buckets (preserves reset jumps + end-of-bucket)
  /// - 48h–30d: 1-hour buckets (preserves reset jumps + end-of-hour)
  /// Older samples gracefully age into coarser buckets and are never prematurely evicted before 30d.
  public static func compact(
    _ samples: [QuotaHistorySample],
    now: Date = Date()
  ) -> [QuotaHistorySample] {
    let minTime = now.addingTimeInterval(-retentionSeconds)
    let ordered = samples
      .filter { $0.time >= minTime && $0.time <= now }
      .map { QuotaHistorySample(time: $0.time, remaining: min(100, max(0, $0.remaining))) }
      .sorted { $0.time < $1.time }
    guard !ordered.isEmpty else { return [] }

    let midCutoff = now.addingTimeInterval(-midTierSeconds)
    let fineCutoff = now.addingTimeInterval(-fineTierSeconds)

    var olderByHour = [Int64: [QuotaHistorySample]]()
    var midByQuarter = [Int64: [QuotaHistorySample]]()
    var fine = [QuotaHistorySample]()

    for sample in ordered {
      if sample.time < midCutoff {
        let hour = Int64(floor(sample.time.timeIntervalSince1970 / 3600.0))
        olderByHour[hour, default: []].append(sample)
      } else if sample.time < fineCutoff {
        let quarter = Int64(floor(sample.time.timeIntervalSince1970 / 900.0))
        midByQuarter[quarter, default: []].append(sample)
      } else {
        fine.append(sample)
      }
    }

    func compactBuckets(_ groups: [Int64: [QuotaHistorySample]]) -> [QuotaHistorySample] {
      var out = [QuotaHistorySample]()
      for key in groups.keys.sorted() {
        guard let bucket = groups[key], !bucket.isEmpty else { continue }
        var keptReset = false
        for idx in 1..<bucket.count {
          if bucket[idx].remaining > bucket[idx - 1].remaining + 1.0 {
            out.append(bucket[idx - 1])
            out.append(bucket[idx])
            keptReset = true
            break
          }
        }
        if let last = bucket.last {
          if !keptReset || out.last?.time != last.time {
            out.append(last)
          }
        }
      }
      return out
    }

    var compactedFine = [QuotaHistorySample]()
    for sample in fine {
      if let last = compactedFine.last {
        let dt = sample.time.timeIntervalSince(last.time)
        let delta = sample.remaining - last.remaining
        if dt < 120 && abs(delta) < 0.5 && delta <= 1.0 {
          compactedFine[compactedFine.count - 1] = sample
          continue
        }
      }
      compactedFine.append(sample)
    }

    return compactBuckets(olderByHour) + compactBuckets(midByQuarter) + compactedFine
  }
}

public enum QuotaForecastEngine {
  /// Stable, identity-safe series key.
  /// Verified accounts (non-empty `accountId`) keep continuous history across sourceTag switches;
  /// unverified sources (empty `accountId`) are strictly isolated by sourceTag and detail so
  /// switching logins or fallback sources never contaminates another account's history.
  public static func seriesKey(quota: Quota, bucketName: String) -> String {
    let acct = quota.accountId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !acct.isEmpty {
      return "\(quota.id)|acct:\(acct)|\(bucketName)"
    }
    let src = quota.sourceTag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let detail = quota.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    return "\(quota.id)|unverified:\(src):\(detail)|\(bucketName)"
  }

  public static func canonicalProvider(for quota: Quota) -> String {
    if quota.id == "claude" || quota.id.hasPrefix("claude-") || quota.title.lowercased().contains("claude") {
      return "Claude Code"
    }
    if quota.id == "codex" || quota.title.lowercased().contains("codex") { return "Codex" }
    if quota.id == "agy" || quota.id.hasPrefix("agy-") || quota.id.hasPrefix("manager-")
      || quota.title.lowercased().contains("antigravity")
    {
      return "Antigravity"
    }
    if quota.id.hasPrefix("web-") || quota.id.hasPrefix("cache-")
      || quota.title.lowercased().contains("gemini")
    {
      return "Gemini"
    }
    return quota.title
  }

  public static func analyze(
    quota: Quota,
    bucket: Bucket,
    history: [QuotaHistorySample],
    profile: UsageActivityProfile?,
    profileSourceLabel: String? = nil,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> QuotaBucketForecast {
    let kind = QuotaWindowKind.classify(bucket.name)
    let remaining = min(100.0, max(0.0, bucket.remaining))
    let anchorNow = min(now, max(quota.time, now))
    let activeProfile = profile ?? .uniform(provider: canonicalProvider(for: quota))
    let resolvedProfileLabel = profileSourceLabel ?? (activeProfile.provider == "_all" ? "全局" : activeProfile.provider)

    // Strictly truncate history to `quota.time` so an older snapshot never overwrites newer points.
    var ordered = history
      .filter { $0.time <= quota.time && $0.time <= now }
      .sorted { $0.time < $1.time }
    if quota.time <= now {
      if let last = ordered.last, abs(quota.time.timeIntervalSince(last.time)) <= 1 {
        ordered[ordered.count - 1] = QuotaHistorySample(time: quota.time, remaining: remaining)
      } else {
        ordered.append(QuotaHistorySample(time: quota.time, remaining: remaining))
      }
    }

    let chartLookback: TimeInterval = kind == .short5h ? 5 * 3600 : 7 * 86400
    let chartHistory = ordered
      .filter { $0.time >= anchorNow.addingTimeInterval(-chartLookback) }
      .enumerated()
      .map { idx, sample in
        ForecastPoint(time: sample.time, remaining: sample.remaining, isProjected: false, sequence: idx)
      }

    // Unsupported/non-standard windows (e.g. monthly) display history only without fabricated forecasts.
    if kind == .other {
      return QuotaBucketForecast(
        quotaId: quota.id,
        accountId: quota.accountId,
        observedAt: quota.time,
        providerTitle: quota.title,
        accountLabel: quota.accountLabel,
        bucketName: bucket.name,
        windowKind: .other,
        currentRemaining: remaining,
        reset: bucket.reset.flatMap { $0 > anchorNow ? $0 : nil },
        status: .insufficientData,
        confidence: .low,
        burnRatePerHour: nil,
        burnRatePerDay: nil,
        safeBudgetPerHour: nil,
        safeBudgetPerDay: nil,
        predictedDepletion: nil,
        projectedRemainingAtReset: nil,
        sampleCount: ordered.count,
        activeDays: activeProfile.activeDays,
        profileSourceLabel: resolvedProfileLabel,
        weightedTokensPerPercent: nil,
        segmentStart: nil,
        segmentDrop: 0,
        points: chartHistory,
        usedPersonalSchedule: false
      )
    }

    // If the snapshot's reset timestamp has already passed, mark as stale/pending refresh instead of forecasting.
    if let reset = bucket.reset, reset <= anchorNow {
      return QuotaBucketForecast(
        quotaId: quota.id,
        accountId: quota.accountId,
        observedAt: quota.time,
        providerTitle: quota.title,
        accountLabel: quota.accountLabel,
        bucketName: bucket.name,
        windowKind: kind,
        currentRemaining: remaining,
        reset: reset,
        status: .stalePendingRefresh,
        confidence: .low,
        burnRatePerHour: nil,
        burnRatePerDay: nil,
        safeBudgetPerHour: nil,
        safeBudgetPerDay: nil,
        predictedDepletion: nil,
        projectedRemainingAtReset: nil,
        sampleCount: ordered.count,
        activeDays: activeProfile.activeDays,
        profileSourceLabel: resolvedProfileLabel,
        weightedTokensPerPercent: nil,
        segmentStart: nil,
        segmentDrop: 0,
        points: chartHistory,
        usedPersonalSchedule: false
      )
    }

    let validReset = bucket.reset
    let segment = latestPostResetSegment(ordered, windowKind: kind, reset: validReset)
    let segStart = segment.first?.time
    let segDrop = (segment.first?.remaining ?? remaining) - (segment.last?.remaining ?? remaining)

    // Only exact zero (< 0.001%) is exhausted; tiny positive values (e.g. 0.1%–0.34%) stay active.
    if remaining < 0.001 {
      return QuotaBucketForecast(
        quotaId: quota.id,
        accountId: quota.accountId,
        observedAt: quota.time,
        providerTitle: quota.title,
        accountLabel: quota.accountLabel,
        bucketName: bucket.name,
        windowKind: kind,
        currentRemaining: 0,
        reset: validReset,
        status: .exhausted,
        confidence: segment.count >= 2 ? .high : .medium,
        burnRatePerHour: nil,
        burnRatePerDay: nil,
        safeBudgetPerHour: validReset.map { _ in 0 },
        safeBudgetPerDay: validReset.map { _ in 0 },
        predictedDepletion: anchorNow,
        projectedRemainingAtReset: validReset.map { _ in 0 },
        sampleCount: segment.count,
        activeDays: activeProfile.activeDays,
        profileSourceLabel: resolvedProfileLabel,
        weightedTokensPerPercent: nil,
        segmentStart: segStart,
        segmentDrop: max(0, segDrop),
        points: chartHistory,
        usedPersonalSchedule: false
      )
    }

    switch kind {
    case .short5h:
      return analyzeShort5h(
        quota: quota, bucket: bucket, remaining: remaining, reset: validReset,
        segment: segment, segStart: segStart, segDrop: max(0, segDrop),
        chartHistory: chartHistory, profile: activeProfile,
        profileSourceLabel: resolvedProfileLabel, now: anchorNow)
    case .weekly7d:
      return analyzeWeekly(
        quota: quota, bucket: bucket, remaining: remaining, reset: validReset,
        segment: segment, segStart: segStart, segDrop: max(0, segDrop),
        chartHistory: chartHistory, profile: activeProfile,
        profileSourceLabel: resolvedProfileLabel, now: anchorNow, calendar: calendar)
    case .other:
      fatalError("Handled above")
    }
  }

  private static func latestPostResetSegment(
    _ ordered: [QuotaHistorySample],
    windowKind: QuotaWindowKind,
    reset: Date?
  ) -> [QuotaHistorySample] {
    guard !ordered.isEmpty else { return [] }
    var start = ordered.count - 1
    while start > 0 {
      if ordered[start].remaining > ordered[start - 1].remaining + 1.0 {
        break
      }
      start -= 1
    }
    var seg = Array(ordered[start...])
    if let reset, windowKind.standardDurationSeconds > 0 {
      let cycleStart = reset.addingTimeInterval(-windowKind.standardDurationSeconds)
      let trimmed = seg.filter { $0.time >= cycleStart.addingTimeInterval(-60) }
      if !trimmed.isEmpty { seg = trimmed }
    }
    return seg
  }

  private static func analyzeShort5h(
    quota: Quota,
    bucket: Bucket,
    remaining: Double,
    reset: Date?,
    segment: [QuotaHistorySample],
    segStart: Date?,
    segDrop: Double,
    chartHistory: [ForecastPoint],
    profile: UsageActivityProfile,
    profileSourceLabel: String,
    now: Date
  ) -> QuotaBucketForecast {
    let hoursUntilReset = reset.map { max(0.02, $0.timeIntervalSince(now) / 3600.0) }
    let safePerHour = hoursUntilReset.map { remaining / $0 }

    var weightedSlopeSum = 0.0
    var weightSum = 0.0
    var activeDropSum = 0.0
    if segment.count >= 2 {
      let latestTime = segment.last!.time
      for i in 1..<segment.count {
        let dtSec = segment[i].time.timeIntervalSince(segment[i - 1].time)
        guard dtSec >= 60 else { continue }
        let dtHours = dtSec / 3600.0
        let drop = segment[i - 1].remaining - segment[i].remaining
        guard drop >= 0 else { continue }
        let slope = drop / dtHours
        let ageMin = max(0, latestTime.timeIntervalSince(segment[i].time) / 60.0)
        var weight = exp(-log(2.0) * ageMin / 45.0) * min(1.5, dtHours * 2.0)
        if drop < 0.05 {
          weight *= 0.25
        } else {
          activeDropSum += drop
        }
        weightedSlopeSum += slope * weight
        weightSum += weight
      }
    }

    var ratePerHour: Double? = nil
    var confidence: ForecastConfidence = .low
    if weightSum > 0 && activeDropSum >= 0.5 {
      let ewma = weightedSlopeSum / weightSum
      if ewma >= 0.1 {
        ratePerHour = ewma
        confidence = segment.count >= 5 ? .high : (segment.count >= 3 ? .medium : .low)
      }
    }

    if ratePerHour == nil, let hoursUntilReset, hoursUntilReset < 4.9 {
      let elapsedHours = max(0.25, 5.0 - hoursUntilReset)
      let used = 100.0 - remaining
      if used >= 1.5 {
        let cycleRate = used / elapsedHours
        if cycleRate >= 0.1 {
          ratePerHour = cycleRate
          confidence = .low
        }
      }
    }

    let depletion: Date? = ratePerHour.map { now.addingTimeInterval((remaining / $0) * 3600.0) }
    let projectedAtReset: Double? = {
      guard let ratePerHour, let hoursUntilReset else { return nil }
      return max(0.0, remaining - ratePerHour * hoursUntilReset)
    }()

    let status: ForecastStatus = {
      guard let ratePerHour, ratePerHour >= 0.1 else { return .insufficientData }
      if let reset, let depletion {
        if depletion < reset { return .willExhaustBeforeReset }
        if (projectedAtReset ?? 100) < 15.0 { return .tight }
        return .comfortable
      }
      return remaining <= 15.0 ? .tight : .steadyNoReset
    }()

    var points = chartHistory
    if let ratePerHour, ratePerHour >= 0.1 {
      let horizonEnd: Date
      if let reset, let depletion {
        horizonEnd = min(reset, depletion)
      } else if let reset {
        horizonEnd = reset
      } else if let depletion {
        horizonEnd = min(depletion, now.addingTimeInterval(5 * 3600))
      } else {
        horizonEnd = now.addingTimeInterval(5 * 3600)
      }
      if horizonEnd > now {
        var seq = 0
        // Always include explicit projection start at `now` so the dashed line connects seamlessly.
        points.append(ForecastPoint(time: now, remaining: remaining, isProjected: true, sequence: seq))
        seq += 1
        let steps = 8
        let totalSec = horizonEnd.timeIntervalSince(now)
        for s in 1...steps {
          let t = now.addingTimeInterval(totalSec * Double(s) / Double(steps))
          let rawRem = remaining - ratePerHour * (t.timeIntervalSince(now) / 3600.0)
          let rem = rawRem < 1e-6 ? 0.0 : rawRem
          points.append(ForecastPoint(time: t, remaining: rem, isProjected: true, sequence: seq))
          seq += 1
        }
      }
    }

    return QuotaBucketForecast(
      quotaId: quota.id,
      accountId: quota.accountId,
      observedAt: quota.time,
      providerTitle: quota.title,
      accountLabel: quota.accountLabel,
      bucketName: bucket.name,
      windowKind: .short5h,
      currentRemaining: remaining,
      reset: reset,
      status: status,
      confidence: confidence,
      burnRatePerHour: ratePerHour,
      burnRatePerDay: ratePerHour.map { $0 * 24.0 },
      safeBudgetPerHour: safePerHour,
      safeBudgetPerDay: safePerHour.map { $0 * 24.0 },
      predictedDepletion: depletion,
      projectedRemainingAtReset: projectedAtReset,
      sampleCount: segment.count,
      activeDays: profile.activeDays,
      profileSourceLabel: profileSourceLabel,
      weightedTokensPerPercent: nil,
      segmentStart: segStart,
      segmentDrop: segDrop,
      points: points,
      usedPersonalSchedule: false
    )
  }

  private static func analyzeWeekly(
    quota: Quota,
    bucket: Bucket,
    remaining: Double,
    reset: Date?,
    segment: [QuotaHistorySample],
    segStart: Date?,
    segDrop: Double,
    chartHistory: [ForecastPoint],
    profile: UsageActivityProfile,
    profileSourceLabel: String,
    now: Date,
    calendar: Calendar
  ) -> QuotaBucketForecast {
    let windowDays = 7.0
    let daysUntilReset = reset.map { max(0.04, $0.timeIntervalSince(now) / 86400.0) }
    let safePerDay = daysUntilReset.map { remaining / $0 }

    var cycleDailyBurn: Double? = nil
    if let daysUntilReset, daysUntilReset < windowDays - 0.05 {
      let elapsedDays = max(0.25, windowDays - daysUntilReset)
      let used = 100.0 - remaining
      if used >= 1.0 {
        cycleDailyBurn = used / elapsedDays
      }
    }

    var segmentDailyBurn: Double? = nil
    var recent48hDailyBurn: Double? = nil
    var spanHours = 0.0
    if let first = segment.first, let last = segment.last, segment.count >= 2 {
      spanHours = last.time.timeIntervalSince(first.time) / 3600.0
      let drop = first.remaining - last.remaining
      if spanHours >= 6.0 && drop >= 0.5 {
        segmentDailyBurn = drop / (spanHours / 24.0)
      }
      if spanHours >= 24.0 {
        let cutoff48 = last.time.addingTimeInterval(-48 * 3600)
        if let anchor = segment.first(where: { $0.time >= cutoff48 }) {
          let dtH = last.time.timeIntervalSince(anchor.time) / 3600.0
          let d48 = anchor.remaining - last.remaining
          if dtH >= 6.0 && d48 >= 0.5 {
            recent48hDailyBurn = d48 / (dtH / 24.0)
          }
        }
      }
    }

    let dailyBurn: Double? = {
      if let cycle = cycleDailyBurn, let recent = recent48hDailyBurn {
        return 0.6 * cycle + 0.4 * recent
      }
      if let cycle = cycleDailyBurn, let seg = segmentDailyBurn {
        return 0.65 * cycle + 0.35 * seg
      }
      return segmentDailyBurn ?? cycleDailyBurn
    }()

    let usedPersonalSchedule = profile.activeDays >= 3
    let confidence: ForecastConfidence = {
      guard dailyBurn != nil else { return .low }
      if profile.activeDays >= 7 && (spanHours >= 24 || segment.count >= 6) { return .high }
      if profile.activeDays >= 3 || spanHours >= 12 || segment.count >= 4 { return .medium }
      return .low
    }()

    guard let dailyBurn, dailyBurn >= 0.2 else {
      return QuotaBucketForecast(
        quotaId: quota.id,
        accountId: quota.accountId,
        observedAt: quota.time,
        providerTitle: quota.title,
        accountLabel: quota.accountLabel,
        bucketName: bucket.name,
        windowKind: .weekly7d,
        currentRemaining: remaining,
        reset: reset,
        status: .insufficientData,
        confidence: .low,
        burnRatePerHour: nil,
        burnRatePerDay: nil,
        safeBudgetPerHour: safePerDay.map { $0 / 24.0 },
        safeBudgetPerDay: safePerDay,
        predictedDepletion: nil,
        projectedRemainingAtReset: nil,
        sampleCount: segment.count,
        activeDays: profile.activeDays,
        profileSourceLabel: profileSourceLabel,
        weightedTokensPerPercent: nil,
        segmentStart: segStart,
        segmentDrop: segDrop,
        points: chartHistory,
        usedPersonalSchedule: usedPersonalSchedule
      )
    }

    // Hour-by-hour simulation aligned strictly to real calendar hour boundaries (DST-safe).
    let maxHours = Int(ceil(max(daysUntilReset ?? 7.0, 14.0) * 24.0))
    let cappedHours = min(336, max(24, maxHours))
    var simRemaining = remaining
    var cursor = now
    var depletion: Date? = nil
    var remainingAtReset: Double? = nil
    var seq = 0
    var projectedPoints = [ForecastPoint(time: now, remaining: remaining, isProjected: true, sequence: seq)]
    seq += 1

    let chartHorizon = reset ?? now.addingTimeInterval(7 * 86400)
    var stepIndex = 0
    while stepIndex < cappedHours {
      let comps = calendar.dateComponents([.hour, .minute, .second, .weekday], from: cursor)
      let hour = comps.hour ?? 0
      let minute = comps.minute ?? 0
      let second = comps.second ?? 0
      let weekday = comps.weekday ?? 2
      let isWeekend = (weekday == 1 || weekday == 7)

      let secsToNextHour = Double(3600 - (minute * 60 + second))
      let stepSec = max(1.0, secsToNextHour)
      let nextCursor = cursor.addingTimeInterval(stepSec)
      let fraction = stepSec / 3600.0

      let dayMult = usedPersonalSchedule
        ? (isWeekend ? profile.weekendFactor : profile.weekdayFactor) : 1.0
      let hourWeight = usedPersonalSchedule ? profile.hourlyWeights[hour] : (1.0 / 24.0)
      let stepBurn = dailyBurn * dayMult * hourWeight * fraction

      if let reset, remainingAtReset == nil, reset >= cursor && reset <= nextCursor {
        let ratio = stepSec > 0 ? reset.timeIntervalSince(cursor) / stepSec : 0
        let rem = simRemaining - stepBurn * ratio
        remainingAtReset = rem < 1e-6 ? 0.0 : rem
      }

      if depletion == nil && stepBurn > 0 && simRemaining - stepBurn <= 1e-6 {
        let fracToZero = min(1.0, max(0.0, simRemaining / stepBurn))
        let crossTime = cursor.addingTimeInterval(stepSec * fracToZero)
        depletion = crossTime
        if crossTime <= chartHorizon {
          projectedPoints.append(ForecastPoint(time: crossTime, remaining: 0, isProjected: true, sequence: seq))
          seq += 1
        }
        simRemaining = 0
      } else {
        simRemaining = max(0.0, simRemaining - stepBurn)
      }

      cursor = nextCursor
      stepIndex += 1

      if cursor <= chartHorizon && (stepIndex % 3 == 0 || simRemaining == 0) {
        if projectedPoints.last?.time != cursor {
          projectedPoints.append(
            ForecastPoint(time: cursor, remaining: simRemaining, isProjected: true, sequence: seq))
          seq += 1
        }
      }
      if depletion != nil && (reset == nil || remainingAtReset != nil) {
        break
      }
    }

    // Only populate remainingAtReset if the simulation actually reached `reset` (or already depleted).
    if let reset, remainingAtReset == nil {
      if depletion != nil && depletion! <= reset {
        remainingAtReset = 0
      } else if cursor >= reset {
        remainingAtReset = simRemaining
      }
    }
    if let reset, let remReset = remainingAtReset, reset > now,
      depletion == nil || depletion! > reset
    {
      if projectedPoints.last?.time != reset {
        projectedPoints.append(
          ForecastPoint(time: reset, remaining: remReset, isProjected: true, sequence: seq))
      }
    }

    let status: ForecastStatus = {
      if let reset {
        if let depletion, depletion < reset { return .willExhaustBeforeReset }
        if let rem = remainingAtReset {
          return rem < 15.0 ? .tight : .comfortable
        }
        return .steadyNoReset
      }
      return remaining <= 15.0 ? .tight : .steadyNoReset
    }()

    return QuotaBucketForecast(
      quotaId: quota.id,
      accountId: quota.accountId,
      observedAt: quota.time,
      providerTitle: quota.title,
      accountLabel: quota.accountLabel,
      bucketName: bucket.name,
      windowKind: .weekly7d,
      currentRemaining: remaining,
      reset: reset,
      status: status,
      confidence: confidence,
      burnRatePerHour: dailyBurn / 24.0,
      burnRatePerDay: dailyBurn,
      safeBudgetPerHour: safePerDay.map { $0 / 24.0 },
      safeBudgetPerDay: safePerDay,
      predictedDepletion: depletion,
      projectedRemainingAtReset: remainingAtReset,
      sampleCount: segment.count,
      activeDays: profile.activeDays,
      profileSourceLabel: profileSourceLabel,
      weightedTokensPerPercent: nil,
      segmentStart: segStart,
      segmentDrop: segDrop,
      points: chartHistory + projectedPoints,
      usedPersonalSchedule: usedPersonalSchedule
    )
  }
}
