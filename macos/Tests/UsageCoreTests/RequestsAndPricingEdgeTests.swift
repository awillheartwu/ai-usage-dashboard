import Foundation
import Testing

@testable import UsageCore

private func pricingEvent(
  id: String = "e",
  time: Date = Date(timeIntervalSince1970: 1000),
  model: String,
  input: Int = 1_000_000,
  cached: Int? = 0,
  output: Int = 0,
  write: Int? = nil,
  cost: Double? = nil,
  currency: String? = nil
) -> Event {
  Event(
    id: id, time: time, provider: "Codex", model: model, session: "s-" + id,
    input: input, cached: cached, output: output, write: write, account: "主号",
    duration: nil, first: nil, status: 200, source: "native", cost: cost, currency: currency)
}

private func allFinite(_ snapshot: AnalyticsSnapshot) -> Bool {
  func finite(_ value: Double?) -> Bool {
    guard let value else { return true }
    return value.isFinite
  }
  if !finite(snapshot.summary.ratio) { return false }
  for value in snapshot.summary.costs.values where !value.isFinite {
    return false
  }
  for model in snapshot.models {
    if !finite(model.hitRate) { return false }
    for value in model.costs.values where !value.isFinite {
      return false
    }
  }
  for row in snapshot.perf {
    if !finite(row.durationP50) || !finite(row.durationP95) || !finite(row.ttftP50)
      || !finite(row.avgTPS)
    {
      return false
    }
  }
  for provider in snapshot.providers.values {
    if !finite(provider.ratio) { return false }
    for value in provider.costs.values where !value.isFinite {
      return false
    }
  }
  return true
}

@Test func requestsPageTotalPagesHandlesEmptyExactRemainderAndNonPositiveSizes() {
  #expect(RequestsPage().totalPages == 1)
  #expect(RequestsPage(totalCount: 0, pageSize: 50).totalPages == 1)
  #expect(RequestsPage(totalCount: 0, pageSize: 0).totalPages == 1)
  #expect(RequestsPage(totalCount: 0, pageSize: -20).totalPages == 1)
  #expect(RequestsPage(totalCount: 1, pageSize: 50).totalPages == 1)
  #expect(RequestsPage(totalCount: 100, pageSize: 25).totalPages == 4)
  #expect(RequestsPage(totalCount: 101, pageSize: 25).totalPages == 5)
  #expect(RequestsPage(totalCount: 25, pageSize: 25).totalPages == 1)
  #expect(RequestsPage(totalCount: 25, pageSize: 1).totalPages == 25)
  #expect(RequestsPage(totalCount: 25, pageSize: 0).totalPages == 25)
  #expect(RequestsPage(totalCount: 25, pageSize: -10).totalPages == 25)
  #expect(RequestsPage(totalCount: 7, pageSize: 3).totalPages == 3)
}

@Test func summaryPrefersExactPriceOverNewerPrefixMatch() {
  let eventTime = Date(timeIntervalSince1970: 2000)
  let exact = Price(
    model: "gpt-5.4-2026", input: 10, read: 0, output: 0, date: Date(timeIntervalSince1970: 100))
  let prefix = Price(
    model: "gpt-5.4", input: 2, read: 0, output: 0, date: Date(timeIntervalSince1970: 1500))
  let event = pricingEvent(id: "dated", time: eventTime, model: "gpt-5.4-2026")

  let exactWins = Summary([event], prices: [prefix, exact])
  #expect(abs((exactWins.costs["USD"] ?? -1) - 10) < 1e-9)
  #expect(exactWins.unpriced == 0)

  let prefixOnly = Summary([event], prices: [prefix])
  #expect(abs((prefixOnly.costs["USD"] ?? -1) - 2) < 1e-9)
  #expect(prefixOnly.unpriced == 0)
}

@Test func summarySelectsLatestPriceEffectiveAtEventTime() {
  let old = Price(
    model: "gpt-5.4", input: 1, read: 0, output: 0, date: Date(timeIntervalSince1970: 0))
  let newer = Price(
    model: "gpt-5.4", input: 3, read: 0, output: 0, date: Date(timeIntervalSince1970: 500))
  let future = Price(
    model: "gpt-5.4", input: 5, read: 0, output: 0, date: Date(timeIntervalSince1970: 1500))
  let allPrices = [old, newer, future]

  let beforeNew = pricingEvent(
    id: "old", time: Date(timeIntervalSince1970: 400), model: "gpt-5.4")
  let atBoundary = pricingEvent(
    id: "boundary", time: Date(timeIntervalSince1970: 500), model: "gpt-5.4")
  let between = pricingEvent(
    id: "mid", time: Date(timeIntervalSince1970: 1000), model: "gpt-5.4")
  let afterFuture = pricingEvent(
    id: "new", time: Date(timeIntervalSince1970: 1600), model: "gpt-5.4")

  #expect(abs((Summary([beforeNew], prices: allPrices).costs["USD"] ?? -1) - 1) < 1e-9)
  #expect(abs((Summary([atBoundary], prices: allPrices).costs["USD"] ?? -1) - 3) < 1e-9)
  #expect(abs((Summary([between], prices: allPrices).costs["USD"] ?? -1) - 3) < 1e-9)
  #expect(abs((Summary([afterFuture], prices: allPrices).costs["USD"] ?? -1) - 5) < 1e-9)

  let futureOnly = Summary([beforeNew], prices: [future])
  #expect(futureOnly.costs.isEmpty)
  #expect(futureOnly.unpriced == 1)

  let versioned = pricingEvent(
    id: "versioned", time: Date(timeIntervalSince1970: 1600), model: "GPT-5.4-2026")
  let prefixMatch = Summary([versioned], prices: [newer])
  #expect(abs((prefixMatch.costs["USD"] ?? -1) - 3) < 1e-9)
}

@Test func summarySeparatesCurrenciesAndHandlesMissingCachedWithoutZeroCost() {
  let usd = Price(model: "a", input: 10, read: 1, write: 5, output: 20, currency: "USD")
  let cny = Price(model: "b", input: 7, read: 0.7, write: 1.4, output: 14, currency: "CNY")

  let usdEvent = pricingEvent(
    id: "usd", model: "a", input: 1_000, cached: 700, output: 100, write: 100)
  let cnyEvent = pricingEvent(id: "cny", model: "b", input: 2_000_000, cached: 0, output: 0)
  let fallbackEvent = pricingEvent(
    id: "fallback", model: "a", input: 1_000, cached: nil, output: 100, cost: 0.42,
    currency: "EUR")
  let unpricedEvent = pricingEvent(
    id: "unpriced", model: "a", input: 1_000, cached: nil, output: 100)

  #expect(usd.amount(fallbackEvent) == nil)
  #expect(usd.amount(unpricedEvent) == nil)

  let summary = Summary(
    [usdEvent, cnyEvent, fallbackEvent, unpricedEvent], prices: [usd, cny])

  #expect(abs((summary.costs["USD"] ?? -1) - 0.0052) < 1e-9)
  #expect(abs((summary.costs["CNY"] ?? -1) - 14) < 1e-9)
  #expect(abs((summary.costs["EUR"] ?? -1) - 0.42) < 1e-9)
  #expect(summary.costs.count == 3)
  #expect(summary.unpriced == 1)
  #expect(summary.count == 4)
  #expect(summary.measured == 4)
  #expect(summary.input == 2_003_000)
  #expect(summary.hits == 700)
  #expect(summary.denominator == 2_001_000)
  #expect(abs((summary.ratio ?? -1) - 700.0 / 2_001_000.0) < 1e-12)
  #expect(summary.fees.contains("CNY"))
  #expect(summary.fees.contains("EUR"))
  #expect(summary.fees.contains("USD"))

  let costWithoutCurrency = pricingEvent(
    id: "no-currency", model: "a", input: 100, cached: nil, output: 10, cost: 0.5)
  let guarded = Summary([costWithoutCurrency], prices: [usd])
  #expect(guarded.unpriced == 1)
  #expect(guarded.costs.isEmpty)
}

@Test func analyticsSnapshotHandlesEmptyAndDegenerateTimingWithoutNonFiniteValues() throws {
  let prices = [
    Price(model: "m-missing", input: 2, read: 0.2, output: 4),
    Price(model: "m-equal", input: 2, read: 0.2, output: 4),
    Price(model: "m-zero", input: 2, read: 0.2, output: 4),
    Price(model: "m-inverted", input: 2, read: 0.2, output: 4),
  ]

  let empty = AnalyticsSnapshot.compute(events: [], range: .custom, prices: prices)
  #expect(empty.summary.count == 0)
  #expect(empty.summary.measured == 0)
  #expect(empty.summary.unpriced == 0)
  #expect(empty.summary.ratio == nil)
  #expect(empty.summary.costs.isEmpty)
  #expect(empty.models.isEmpty)
  #expect(empty.trend.isEmpty)
  #expect(empty.perf.isEmpty)
  #expect(empty.providers.isEmpty)
  #expect(empty.accounts.isEmpty)
  #expect(empty.modelNames.isEmpty)
  #expect(allFinite(empty))

  let base = Date(timeIntervalSince1970: 1_800_000_000)
  func timingEvent(
    _ id: String, _ model: String, duration: Int? = nil, first: Int? = nil, output: Int = 100
  ) -> Event {
    Event(
      id: id, time: base, provider: "Codex", model: model, session: "s-" + id, input: 1000,
      cached: 500, output: output, duration: duration, first: first)
  }
  let events = [
    timingEvent("missing", "m-missing", duration: nil, first: nil),
    timingEvent("equal", "m-equal", duration: 1_000, first: 1_000, output: 120),
    timingEvent("zero", "m-zero", duration: 0, first: 0, output: 120),
    timingEvent("inverted", "m-inverted", duration: 1_000, first: 5_000, output: 100),
  ]
  let snapshot = AnalyticsSnapshot.compute(events: events, range: .hour1, prices: prices)

  #expect(snapshot.summary.count == 4)
  #expect(snapshot.summary.measured == 4)
  #expect(snapshot.summary.unpriced == 0)
  #expect(snapshot.summary.ratio != nil)
  #expect(snapshot.perf.count == 3)
  #expect(!snapshot.perf.contains { $0.model == "m-missing" })
  #expect(snapshot.trend.count == 1)
  #expect(snapshot.trend[0].count == 4)
  #expect(snapshot.providers["Codex"]?.count == 4)

  let equal = try #require(snapshot.perf.first { $0.model == "m-equal" })
  #expect(equal.samples == 1)
  #expect(equal.durationP50 == 1_000)
  #expect(equal.durationP95 == 1_000)
  #expect(equal.ttftP50 == 1_000)
  #expect(abs((equal.avgTPS ?? -1) - 120_000) < 1e-6)

  let zero = try #require(snapshot.perf.first { $0.model == "m-zero" })
  #expect(zero.samples == 1)
  #expect(zero.durationP50 == nil)
  #expect(zero.durationP95 == nil)
  #expect(zero.ttftP50 == 0)
  #expect(zero.avgTPS == nil)

  let inverted = try #require(snapshot.perf.first { $0.model == "m-inverted" })
  #expect(inverted.samples == 1)
  #expect(inverted.durationP50 == 1_000)
  #expect(inverted.durationP95 == 1_000)
  #expect(inverted.ttftP50 == 5_000)
  #expect(abs((inverted.avgTPS ?? -1) - 100_000) < 1e-6)

  #expect(allFinite(snapshot))
}
