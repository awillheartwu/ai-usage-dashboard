import Foundation
import Testing

@testable import UsageCore

private func statsDate(
  _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0,
  calendar: Calendar = .current
) -> Date {
  calendar.date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func analyticsFixture() -> (
  events: [Event], prices: [Price], hour10: Date, hour11: Date, nextDayHour10: Date,
  day1Start: Date, day2Start: Date
) {
  let cal = Calendar.current
  let morning = statsDate(2026, 12, 20, 10, 15, calendar: cal)
  let day1Start = cal.startOfDay(for: morning)
  let hour10 = statsDate(2026, 12, 20, 10, calendar: cal)
  let hour11 = statsDate(2026, 12, 20, 11, calendar: cal)
  let nextDay = cal.date(byAdding: .day, value: 1, to: morning)!
  let nextDayHour10 = statsDate(2026, 12, 21, 10, calendar: cal)
  let day2Start = cal.startOfDay(for: nextDay)
  let prices = [
    Price(model: "gpt-5.4", input: 2.50, read: 0.25, output: 15.00),
    Price(model: "gemini-3-pro", input: 2.00, read: 0.20, output: 12.00),
  ]
  let events = [
    Event(
      id: "e1", time: morning, provider: "Codex", model: "gpt-5.4", session: "s1",
      input: 1000, cached: 800, output: 200, account: "主号", duration: 5000, first: 1000),
    Event(
      id: "e2", time: morning.addingTimeInterval(1800), provider: "Codex", model: "gpt-5.4",
      session: "s2", input: 500, cached: 250, output: 100, account: "小号", duration: 4000,
      first: 2000),
    Event(
      id: "e3", time: morning.addingTimeInterval(3600), provider: "Antigravity",
      model: "gemini-3-pro", session: "s3", input: 2000, cached: 1000, output: 400,
      duration: 8000, first: 2000),
    Event(
      id: "e4", time: nextDay, provider: "Codex", model: "gpt-5.4", session: "s4", input: 300,
      cached: 100, output: 50, account: "主号"),
  ]
  return (events, prices, hour10, hour11, nextDayHour10, day1Start, day2Start)
}

@Test func builtinPricesAreNonEmptyNonNegativeAndMarkedBuiltin() {
  #expect(!DefaultPrices.builtin.isEmpty)
  #expect(Set(DefaultPrices.builtin.map(\.model)).count == DefaultPrices.builtin.count)
  for price in DefaultPrices.builtin {
    #expect(price.isBuiltin)
    #expect(price.input >= 0)
    #expect(price.read >= 0)
    #expect(price.write >= 0)
    #expect(price.output >= 0)
    #expect(!price.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }
}

@Test func effectivePricesOverrideMatchingBuiltinCaseInsensitivelyAndKeepOthers() throws {
  let builtin = try #require(DefaultPrices.builtin.first)
  let override = Price(
    model: "  \(builtin.model.uppercased())  ", input: 99, read: 9.9, write: 4.4, output: 199,
    currency: "CNY")
  let effective = DefaultPrices.effective(custom: [override])

  #expect(effective.count == DefaultPrices.builtin.count)
  #expect(effective.first == override)
  #expect(effective.filter(\.isBuiltin).count == DefaultPrices.builtin.count - 1)
  #expect(
    !effective.contains {
      $0.isBuiltin && $0.model.lowercased() == builtin.model.lowercased()
    })
  for other in DefaultPrices.builtin.dropFirst() {
    #expect(effective.contains(other))
  }
  let overriddenEvent = Event(
    id: "override", time: Date(timeIntervalSince1970: 100), provider: "Codex",
    model: builtin.model.uppercased(), session: "s", input: 1_000_000, cached: 0, output: 0)
  let overriddenSummary = Summary([overriddenEvent], prices: effective)
  #expect(overriddenSummary.unpriced == 0)
  #expect(abs((overriddenSummary.costs["CNY"] ?? -1) - 99) < 1e-9)

  let extra = Price(model: "acme-local-model", input: 1, read: 0.5, output: 2)
  let withExtra = DefaultPrices.effective(custom: [extra])
  #expect(withExtra.count == DefaultPrices.builtin.count + 1)
  #expect(withExtra.first == extra)
  #expect(Array(withExtra.dropFirst()) == DefaultPrices.builtin)
  #expect(DefaultPrices.effective(custom: []) == DefaultPrices.builtin)
}

@Test func priceModelMatchingHandlesExactVersionPrefixesAndFalsePositives() {
  let price = Price(model: "gpt-5.4", input: 2.5, read: 0.25, output: 15)

  #expect(price.matches(model: "gpt-5.4"))
  #expect(price.matches(model: "  GPT-5.4  "))
  #expect(price.matches(model: "gpt-5.4-2026"))
  #expect(price.matches(model: "gpt-5.4.1"))
  #expect(price.matches(model: "gpt-5.4/latest"))
  #expect(price.matches(model: "GPT-5.4-2026-preview"))

  #expect(!price.matches(model: "gpt-50"))
  #expect(!price.matches(model: "gpt-5"))
  #expect(!price.matches(model: "gpt-5.4x"))
  #expect(!price.matches(model: "gpt-5.4_2026"))
  #expect(!price.matches(model: "gpt-5.40"))
  #expect(!price.matches(model: "gpt-5.5"))

  let gpt5 = Price(model: "gpt-5", input: 1, read: 0.1, output: 2)
  #expect(gpt5.matches(model: "gpt-5-2026"))
  #expect(gpt5.matches(model: "gpt-5.4"))
  #expect(!gpt5.matches(model: "gpt-50"))
  #expect(!gpt5.matches(model: "gpt-5x"))

  let trimmed = Price(model: "  gpt-5.4  ", input: 1, read: 0.1, output: 2)
  #expect(trimmed.matches(model: "gpt-5.4-2026"))

  let empty = Price(model: "", input: 1, read: 0.1, output: 2)
  #expect(!empty.matches(model: "gpt-5"))

  // Provider-prefixed models (e.g. "deepseek/deepseek-flash") automatically match canonical price entries.
  let dsFlash = Price(model: "deepseek-flash", input: 0.30, read: 0.006, output: 1.20)
  #expect(dsFlash.matches(model: "deepseek/deepseek-flash"))
  #expect(dsFlash.matches(model: "DeepSeek/DeepSeek-Flash-2026"))
  #expect(!dsFlash.matches(model: "deepseek/deepseek-chat"))

  let ev = Event(
    id: "ds-prefixed", time: Date(timeIntervalSince1970: 1_700_000_000),
    provider: "DeepSeek", model: "deepseek/deepseek-flash", session: "s1",
    input: 1_000_000, cached: 0, output: 1_000_000, source: "codex", cost: nil)
  let summary = Summary([ev], prices: [Price(model: "deepseek", input: 99, read: 99, output: 99), dsFlash])
  #expect(summary.unpriced == 0)
  #expect(abs((summary.costs["USD"] ?? -1) - 1.50) < 1e-9)

  // Explicit prefixed override still beats canonical tail price.
  let explicit = Price(model: "deepseek/deepseek-flash", input: 2.0, read: 0, output: 3.0)
  let explicitSummary = Summary([ev], prices: [dsFlash, explicit])
  #expect(abs((explicitSummary.costs["USD"] ?? -1) - 5.0) < 1e-9)
}

@Test func analyticsSnapshotAggregatesSummaryModelsProvidersAndAccounts() {
  let fixture = analyticsFixture()
  let snapshot = AnalyticsSnapshot.compute(
    events: fixture.events, range: .day7, prices: fixture.prices)

  #expect(snapshot.summary.count == 4)
  #expect(snapshot.summary.measured == 4)
  #expect(snapshot.summary.input == 3800)
  #expect(snapshot.summary.output == 750)
  #expect(snapshot.summary.hits == 2150)
  #expect(snapshot.summary.denominator == 3800)
  #expect(snapshot.summary.unpriced == 0)
  #expect(abs((snapshot.summary.ratio ?? -1) - 2150.0 / 3800.0) < 1e-12)
  #expect(abs((snapshot.summary.costs["USD"] ?? -1) - 0.0141625) < 1e-9)

  let codex = snapshot.providers["Codex"]
  #expect(codex?.count == 3)
  #expect(codex?.input == 1800)
  #expect(codex?.output == 350)
  #expect(codex?.hits == 1150)
  #expect(abs((codex?.ratio ?? -1) - 1150.0 / 1800.0) < 1e-12)
  #expect(abs((codex?.costs["USD"] ?? -1) - 0.0071625) < 1e-9)

  let agy = snapshot.providers["Antigravity"]
  #expect(agy?.count == 1)
  #expect(agy?.input == 2000)
  #expect(agy?.output == 400)
  #expect(agy?.hits == 1000)
  #expect(abs((agy?.costs["USD"] ?? -1) - 0.007) < 1e-9)

  #expect(snapshot.models.map(\.id) == ["Antigravity::gemini-3-pro", "Codex::gpt-5.4"])
  let agyModel = snapshot.models[0]
  #expect(agyModel.provider == "Antigravity")
  #expect(agyModel.model == "gemini-3-pro")
  #expect(agyModel.count == 1)
  #expect(agyModel.input == 2000)
  #expect(agyModel.cached == 1000)
  #expect(agyModel.missed == 1000)
  #expect(agyModel.output == 400)
  #expect(agyModel.hitRate == 0.5)

  let codexModel = snapshot.models[1]
  #expect(codexModel.provider == "Codex")
  #expect(codexModel.model == "gpt-5.4")
  #expect(codexModel.count == 3)
  #expect(codexModel.input == 1800)
  #expect(codexModel.cached == 1150)
  #expect(codexModel.missed == 650)
  #expect(codexModel.output == 350)
  #expect(abs((codexModel.hitRate ?? -1) - 1150.0 / 1800.0) < 1e-12)
  #expect(abs((codexModel.costs["USD"] ?? -1) - 0.0071625) < 1e-9)

  #expect(snapshot.accounts.count == 3)
  #expect(Set(snapshot.accounts) == Set(["主号", "小号", "未知"]))
  #expect(snapshot.accounts == snapshot.accounts.sorted())
  #expect(snapshot.modelNames == ["gemini-3-pro", "gpt-5.4"])
  #expect(snapshot.perf.map(\.samples) == [2, 1])
  #expect(snapshot.perf.first?.model == "gpt-5.4")
}

@Test func analyticsSnapshotBucketsTrendHourlyAndDailyByRange() {
  let fixture = analyticsFixture()
  let expectedHourly = [
    TrendPoint(bucket: fixture.hour10, input: 1500, output: 300, count: 2),
    TrendPoint(bucket: fixture.hour11, input: 2000, output: 400, count: 1),
    TrendPoint(bucket: fixture.nextDayHour10, input: 300, output: 50, count: 1),
  ]
  let expectedDaily = [
    TrendPoint(bucket: fixture.day1Start, input: 3500, output: 700, count: 3),
    TrendPoint(bucket: fixture.day2Start, input: 300, output: 50, count: 1),
  ]

  for range in [TimeRange.hour1, .hour5, .day1] {
    let snapshot = AnalyticsSnapshot.compute(
      events: fixture.events, range: range, prices: fixture.prices)
    #expect(snapshot.trend == expectedHourly)
  }
  for range in [TimeRange.day7, .day30, .all, .custom] {
    let snapshot = AnalyticsSnapshot.compute(
      events: fixture.events, range: range, prices: fixture.prices)
    #expect(snapshot.trend == expectedDaily)
  }
}

@Test func analyticsSnapshotComputesPerfPercentilesAndTPS() throws {
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  func event(
    _ id: String, _ provider: String, _ model: String, duration: Int? = nil, first: Int? = nil,
    output: Int = 10
  ) -> Event {
    Event(
      id: id, time: base, provider: provider, model: model, session: "s-" + id, input: 1000,
      cached: 0, output: output, duration: duration, first: first)
  }

  let fiveSamples = [
    event("m5-1", "Codex", "model-m5", duration: 500, first: 400),
    event("m5-2", "Codex", "model-m5", duration: 100, first: 0),
    event("m5-3", "Codex", "model-m5", duration: 400, first: 300),
    event("m5-4", "Codex", "model-m5", duration: 300, first: 200),
    event("m5-5", "Codex", "model-m5", duration: 200, first: 100),
  ]
  let ttftOnly = [
    event("t-1", "Codex", "model-ttft", first: 250, output: 0),
    event("t-2", "Codex", "model-ttft", first: 350, output: 0),
    event("t-3", "Codex", "model-ttft", first: 450, output: 0),
  ]
  let twoSamples = [
    event("m2-1", "Antigravity", "model-m2", duration: 1000, first: 0, output: 100),
    event("m2-2", "Antigravity", "model-m2", duration: 2000, first: 1000, output: 200),
  ]
  let durationOnly = [
    event("m1-1", "DeepSeek", "model-duration-only", duration: 2000, output: 200)
  ]
  let noTiming = [
    event("nt-1", "Codex", "model-no-timing", output: 100)
  ]

  let snapshot = AnalyticsSnapshot.compute(
    events: fiveSamples + ttftOnly + twoSamples + durationOnly + noTiming, range: .hour1)

  #expect(snapshot.perf.map(\.samples) == [5, 3, 2, 1])
  #expect(!snapshot.perf.contains { $0.model == "model-no-timing" })

  let row5 = try #require(snapshot.perf.first { $0.model == "model-m5" })
  #expect(row5.samples == 5)
  #expect(row5.durationP50 == 300)
  #expect(row5.durationP95 == 400)
  #expect(row5.ttftP50 == 200)
  #expect(abs((row5.avgTPS ?? -1) - 100) < 1e-9)

  let rowTtft = try #require(snapshot.perf.first { $0.model == "model-ttft" })
  #expect(rowTtft.samples == 3)
  #expect(rowTtft.durationP50 == nil)
  #expect(rowTtft.durationP95 == nil)
  #expect(rowTtft.ttftP50 == 350)
  #expect(rowTtft.avgTPS == nil)

  let row2 = try #require(snapshot.perf.first { $0.model == "model-m2" })
  #expect(row2.samples == 2)
  #expect(row2.durationP50 == 1000)
  #expect(row2.durationP95 == 1000)
  #expect(row2.ttftP50 == 0)
  #expect(abs((row2.avgTPS ?? -1) - 150) < 1e-9)

  let row1 = try #require(snapshot.perf.first { $0.model == "model-duration-only" })
  #expect(row1.samples == 1)
  #expect(row1.durationP50 == 2000)
  #expect(row1.durationP95 == 2000)
  #expect(row1.ttftP50 == nil)
  #expect(abs((row1.avgTPS ?? -1) - 100) < 1e-9)
}

@Test func timeRangeBoundsCoverEveryRangeAndTolerateReversedCustomDates() throws {
  #expect(TimeRange.allCases.count == 7)
  let cal = Calendar.current
  let now = statsDate(2026, 12, 20, 15, 30, calendar: cal)
  let startOfToday = cal.startOfDay(for: now)
  let endOfToday = try #require(cal.date(byAdding: .day, value: 1, to: startOfToday))
  let day7Start = try #require(cal.date(byAdding: .day, value: -6, to: startOfToday))
  let day30Start = try #require(cal.date(byAdding: .day, value: -29, to: startOfToday))

  let hour1 = TimeRange.hour1.bounds(now: now, customStart: now, customEnd: now)
  #expect(hour1.0 == now.addingTimeInterval(-3600))
  #expect(hour1.1 == now.addingTimeInterval(60))

  let hour5 = TimeRange.hour5.bounds(now: now, customStart: now, customEnd: now)
  #expect(hour5.0 == now.addingTimeInterval(-5 * 3600))
  #expect(hour5.1 == now.addingTimeInterval(60))

  let day1 = TimeRange.day1.bounds(now: now, customStart: now, customEnd: now)
  #expect(day1.0 == startOfToday)
  #expect(day1.1 == endOfToday)

  let day7 = TimeRange.day7.bounds(now: now, customStart: now, customEnd: now)
  #expect(day7.0 == day7Start)
  #expect(day7.1 == endOfToday)

  let day30 = TimeRange.day30.bounds(now: now, customStart: now, customEnd: now)
  #expect(day30.0 == day30Start)
  #expect(day30.1 == endOfToday)

  let all = TimeRange.all.bounds(now: now, customStart: now, customEnd: now)
  #expect(all.0 == .distantPast)
  #expect(all.1 == endOfToday)

  let later = statsDate(2026, 12, 18, 8, 5, calendar: cal)
  let earlier = statsDate(2026, 12, 15, 17, 45, calendar: cal)
  let customStart = cal.startOfDay(for: earlier)
  let customEnd = try #require(
    cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: later)))
  let forward = TimeRange.custom.bounds(now: now, customStart: earlier, customEnd: later)
  let reversed = TimeRange.custom.bounds(now: now, customStart: later, customEnd: earlier)
  #expect(forward.0 == customStart)
  #expect(forward.1 == customEnd)
  #expect(reversed.0 == forward.0)
  #expect(reversed.1 == forward.1)

  let sameDay = TimeRange.custom.bounds(now: now, customStart: earlier, customEnd: earlier)
  let sameDayEnd = try #require(cal.date(byAdding: .day, value: 1, to: customStart))
  #expect(sameDay.0 == customStart)
  #expect(sameDay.1 == sameDayEnd)
}
