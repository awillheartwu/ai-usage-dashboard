import Foundation
import Testing
@testable import UsageCore

@Test func quotaHistoryCompactorPreservesResetsAndSurvivesContinuous7DayPolling() {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  // Simulate 7 full days of continuous 5-minute polling (2,016 observations) with incremental compaction!
  var history = [QuotaHistorySample]()
  let totalSteps = 7 * 24 * 12
  for step in 0...totalSteps {
    let t = start.addingTimeInterval(Double(step) * 300)
    // Simulate a weekly reset jump on day 3.
    let rem = step < 3 * 24 * 12
      ? max(5.0, 100.0 - Double(step) * 0.1)
      : max(10.0, 100.0 - Double(step - 3 * 24 * 12) * 0.08)
    history.append(.init(time: t, remaining: rem))
    history = QuotaHistoryCompactor.compact(history, now: t)
  }

  let end = start.addingTimeInterval(Double(totalSteps) * 300)
  // Must retain samples all the way back to day 0 (never truncated at 24h!).
  let earliest = history.first?.time ?? end
  #expect(end.timeIntervalSince(earliest) > 6.9 * 86400)
  // Reset jump on day 3 must still be detectable in the compacted archive.
  let hasResetJump = zip(history, history.dropFirst()).contains { $1.remaining > $0.remaining + 10.0 }
  #expect(hasResetJump)
  // Bounded compact size (12h fine + 36h quarter-hour + 5d hourly <= ~450 points).
  #expect(history.count < 500)

  // Expired (>30d) & future samples dropped.
  var withBounds = history
  withBounds.append(.init(time: end.addingTimeInterval(-31 * 86400), remaining: 50))
  withBounds.append(.init(time: end.addingTimeInterval(3600), remaining: 99))
  let cleaned = QuotaHistoryCompactor.compact(withBounds, now: end)
  #expect(cleaned.allSatisfy { $0.time >= end.addingTimeInterval(-30 * 86400) && $0.time <= end })
}

@Test func seriesKeyIsolatesAccountsAndUnverifiedSourcesStrictly() {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let codexA = Quota("codex", "Codex", "ChatGPT · Plus", [], time: now, accountId: "codex:aaa")
  let codexB = Quota("codex", "Codex", "ChatGPT · Plus", [], time: now, accountId: "codex:bbb")
  let codexUnverifiedCLI = Quota("codex", "Codex", "ChatGPT · Plus", [], time: now, sourceTag: "实时 CLI")
  let codexUnverifiedFallback = Quota("codex", "Codex", "ChatGPT · Plus", [], time: now, sourceTag: "OpenCodex 降级")

  #expect(
    QuotaForecastEngine.seriesKey(quota: codexA, bucketName: "5 小时")
      != QuotaForecastEngine.seriesKey(quota: codexB, bucketName: "5 小时"))
  #expect(
    QuotaForecastEngine.seriesKey(quota: codexUnverifiedCLI, bucketName: "5 小时")
      != QuotaForecastEngine.seriesKey(quota: codexUnverifiedFallback, bucketName: "5 小时"))

  // Verified AGY account continues across sourceTag switches.
  let agyCLI = Quota(
    "agy-main", "Antigravity", "主号", [], time: now, sourceTag: "实时 CLI", accountId: "main")
  let agyT3 = Quota(
    "agy-main", "Antigravity", "主号", [], time: now, sourceTag: "T3 实时", accountId: "main")
  #expect(
    QuotaForecastEngine.seriesKey(quota: agyCLI, bucketName: "Gemini 7d")
      == QuotaForecastEngine.seriesKey(quota: agyT3, bucketName: "Gemini 7d"))
}

@Test func usageActivityProfileNormalizesHourlyWeightsAndWeekdayWeekendBalance() {
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
  let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 21, minute: 0))!

  var samples = [(time: Date, weightedTokens: Double)]()
  for d in 0..<10 {
    let day = cal.date(byAdding: .day, value: -d, to: now)!
    let wd = cal.component(.weekday, from: day)
    let isWeekend = (wd == 1 || wd == 7)
    let load = isWeekend ? 50_000.0 : 100_000.0
    for h in [20, 21, 22] {
      var comps = cal.dateComponents([.year, .month, .day], from: day)
      comps.hour = h
      comps.minute = 15
      samples.append((cal.date(from: comps)!, load))
    }
  }

  let profile = UsageActivityProfile.build(provider: "Codex", samples: samples, calendar: cal)
  #expect(profile.activeDays == 10)
  #expect(profile.hourlyWeights.count == 24)
  #expect(abs(profile.hourlyWeights.reduce(0, +) - 1.0) < 1e-9)
  #expect(profile.hourlyWeights[21] > profile.hourlyWeights[3] * 10)
  let weekAvg = (5.0 * profile.weekdayFactor + 2.0 * profile.weekendFactor) / 7.0
  #expect(abs(weekAvg - 1.0) < 1e-9)
  #expect(profile.weekdayFactor > profile.weekendFactor)
}

@Test func short5hForecastUsesEwmaHandlesNoResetAndExpiredResetSafely() throws {
  let now = Date(timeIntervalSince1970: 1_800_010_000)
  let reset = now.addingTimeInterval(3 * 3600)
  let history: [QuotaHistorySample] = [
    .init(time: now.addingTimeInterval(-3600), remaining: 90),
    .init(time: now.addingTimeInterval(-2400), remaining: 85),
    .init(time: now.addingTimeInterval(-1200), remaining: 70),
    .init(time: now, remaining: 50),
  ]
  let quota = Quota("codex", "Codex", "", [Bucket("5h", 50, reset)], time: now)
  let forecast = QuotaForecastEngine.analyze(
    quota: quota, bucket: quota.buckets[0], history: history, profile: nil, now: now)

  #expect(forecast.windowKind == .short5h)
  #expect(forecast.status == .willExhaustBeforeReset)
  let rate = try #require(forecast.burnRatePerHour)
  #expect(rate > 35.0)
  let dep = try #require(forecast.predictedDepletion)
  #expect(dep < reset)
  #expect(forecast.projectedRemainingAtReset == 0)
  let projected = forecast.points.filter(\.isProjected)
  #expect(projected.first?.time == now)
  #expect(projected.last?.remaining == 0)
  // All point IDs must be strictly unique for Swift Charts.
  #expect(Set(forecast.points.map(\.id)).count == forecast.points.count)

  // No reset timestamp -> steadyNoReset (never falsely claims "可撑到重置").
  let noResetQ = Quota("agy-alt", "Antigravity", "", [Bucket("Claude 5h", 60, nil)], time: now)
  let noResetForecast = QuotaForecastEngine.analyze(
    quota: noResetQ, bucket: noResetQ.buckets[0], history: history, profile: nil, now: now)
  #expect(noResetForecast.status == .steadyNoReset)

  // Expired reset timestamp -> stalePendingRefresh.
  let expiredQ = Quota(
    "codex", "Codex", "", [Bucket("5h", 40, now.addingTimeInterval(-60))], time: now)
  let expiredForecast = QuotaForecastEngine.analyze(
    quota: expiredQ, bucket: expiredQ.buckets[0], history: history, profile: nil, now: now)
  #expect(expiredForecast.status == .stalePendingRefresh)

  // Tiny positive remaining (0.1%) must NOT be classified as exhausted; exact 0 is exhausted.
  let tinyQ = Quota("agy-alt", "Antigravity", "", [Bucket("5h", 0.1, reset)], time: now)
  let tinyForecast = QuotaForecastEngine.analyze(
    quota: tinyQ, bucket: tinyQ.buckets[0], history: history, profile: nil, now: now)
  #expect(tinyForecast.status != .exhausted)

  // Non-standard window (.other, e.g. monthly) returns history only without fabricated forecast.
  let monthlyQ = Quota("other", "Other", "", [Bucket("月额度", 60, now.addingTimeInterval(20 * 86400))], time: now)
  let monthlyForecast = QuotaForecastEngine.analyze(
    quota: monthlyQ, bucket: monthlyQ.buckets[0], history: history, profile: nil, now: now)
  #expect(monthlyForecast.windowKind == .other)
  #expect(monthlyForecast.status == .insufficientData)
  #expect(monthlyForecast.predictedDepletion == nil)
}

@Test func weeklyForecastRespectsPersonalActiveHoursAndHandlesOlderSnapshotGracefully() throws {
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
  let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 23, minute: 30))!
  let reset = now.addingTimeInterval(4 * 86400)

  var hourWeights = Array(repeating: 0.001, count: 24)
  hourWeights[20] = 0.32
  hourWeights[21] = 0.34
  hourWeights[22] = 0.319
  let sum = hourWeights.reduce(0, +)
  hourWeights = hourWeights.map { $0 / sum }

  let profile = UsageActivityProfile(
    provider: "Codex",
    hourlyWeights: hourWeights,
    weekdayFactor: 1.0,
    weekendFactor: 1.0,
    activeDays: 14
  )

  let segStart = now.addingTimeInterval(-24 * 3600)
  let history: [QuotaHistorySample] = [
    .init(time: segStart, remaining: 50),
    .init(time: now.addingTimeInterval(-12 * 3600), remaining: 40),
    .init(time: now, remaining: 25),
  ]
  let quota = Quota("codex", "Codex", "", [Bucket("7d", 25, reset)], time: now)
  let forecast = QuotaForecastEngine.analyze(
    quota: quota, bucket: quota.buckets[0], history: history, profile: profile,
    now: now, calendar: cal)

  #expect(forecast.windowKind == .weekly7d)
  #expect(forecast.usedPersonalSchedule == true)
  #expect(forecast.status == .willExhaustBeforeReset)
  let dep = try #require(forecast.predictedDepletion)
  #expect(dep < reset)
  let depHour = cal.component(.hour, from: dep)
  #expect((20...23).contains(depHour))
  #expect(Set(forecast.points.map(\.id)).count == forecast.points.count)

  // Stale/older snapshot (earlier than latest history point) must truncate history to snapshot time
  // and remain strictly chronological without crashing or reversing order.
  let olderTime = now.addingTimeInterval(-6 * 3600)
  let olderQ = Quota("codex", "Codex", "", [Bucket("7d", 35, reset)], time: olderTime)
  let olderForecast = QuotaForecastEngine.analyze(
    quota: olderQ, bucket: olderQ.buckets[0], history: history, profile: profile,
    now: now, calendar: cal)
  let histTimes = olderForecast.points.filter { !$0.isProjected }.map(\.time)
  #expect(histTimes == histTimes.sorted())
  #expect((histTimes.last ?? .distantFuture) <= olderTime)
}

@Test func storeComputesActivityProfilesWeightedTokensAndContinuousForecastHistory() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("aiusage-forecast-store-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }

  let store = try Store(directory: root)
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
  let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 21, minute: 0))!

  // Insert real Codex events across 4 days at 20:00 via history import API.
  var events = [Event]()
  for d in 0..<4 {
    let day = cal.date(byAdding: .day, value: -d, to: now)!
    var comps = cal.dateComponents([.year, .month, .day], from: day)
    comps.hour = 20
    comps.minute = 30
    let t = cal.date(from: comps)!
    events.append(
      Event(
        id: "ev-\(d)", time: t, provider: "Codex", model: "gpt-5.4", session: "s-\(d)",
        input: 100_000, cached: 50_000, output: 10_000, source: "native"))
  }
  _ = try await store.history(events, commit: true)

  let profiles = try await store.usageActivityProfiles(days: 30, now: now, calendar: cal)
  let codexProfile = try #require(profiles["Codex"])
  #expect(codexProfile.activeDays == 4)
  #expect(codexProfile.hourlyWeights[20] > codexProfile.hourlyWeights[4] * 5)

  // Exact-window weighted tokens excludes events outside [from, to].
  let winTokens = try await store.weightedTokens(
    provider: "Codex", from: now.addingTimeInterval(-3600), to: now)
  // Expected for 1 event: uncached 50_000 + 0.1*50_000 + 4*10_000 = 95_000.
  #expect(abs(winTokens - 95_000) < 1e-6)

  // Continuous forecast history across sourceTag switches & clearQuotaCache.
  let q1 = Quota(
    "agy-main", "Antigravity", "主号", [Bucket("Gemini 7d", 90, now.addingTimeInterval(5 * 86400))],
    time: now.addingTimeInterval(-3600), sourceTag: "实时 CLI", accountId: "main", accountLabel: "主号")
  let q2 = Quota(
    "agy-main", "Antigravity", "主号", [Bucket("Gemini 7d", 82, now.addingTimeInterval(5 * 86400))],
    time: now, sourceTag: "T3 实时", accountId: "main", accountLabel: "主号")
  _ = try await store.observe(q1, now: q1.time)
  _ = try await store.observe(q2, now: q2.time)

  let key = QuotaForecastEngine.seriesKey(quota: q1, bucketName: "Gemini 7d")
  let hist = try await store.forecastHistory()[key] ?? []
  #expect(hist.count == 2)
  #expect(hist.map(\.remaining) == [90, 82])

  try await store.clearQuotaCache()
  #expect(try await store.forecastHistory().isEmpty)
}
