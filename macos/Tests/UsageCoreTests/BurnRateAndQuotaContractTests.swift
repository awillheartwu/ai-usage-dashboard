import Foundation
import Testing

@testable import UsageCore

private struct LegacyBucketPayload: Encodable {
  let name: String
  let remaining: Double
  let reset: Date?
}

private struct LegacyQuotaPayload: Encodable {
  struct BucketPayload: Encodable {
    let name: String
    let remaining: Double
    let reset: Date?
  }

  let id: String
  let title: String
  let detail: String
  let buckets: [BucketPayload]
  let time: Date
}

private struct LegacyPricePayload: Encodable {
  let model: String
  let input: Double
  let read: Double
  let write: Double
  let output: Double
  let currency: String
  let date: Date
}

@Test func burnRateEstimatesMonotonicConsumptionAndDepletion() throws {
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  let samples = [
    QuotaHistorySample(time: base.addingTimeInterval(7200), remaining: 40),
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 60),
  ]
  let now = base.addingTimeInterval(9000)
  let result = try #require(
    BurnRateCalculator.estimate(samples: samples, currentRemaining: 30, now: now))

  #expect(abs(result.ratePerHour - 20) < 1e-9)
  let depletion = try #require(result.depletion)
  #expect(abs(depletion.timeIntervalSince(now) - 5400) < 1e-6)
}

@Test func burnRateUsesOnlyLatestSegmentAfterQuotaReset() throws {
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  let samples = [
    QuotaHistorySample(time: base, remaining: 90),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 10),
    QuotaHistorySample(time: base.addingTimeInterval(4200), remaining: 100),
    QuotaHistorySample(time: base.addingTimeInterval(11400), remaining: 60),
  ]
  let now = base.addingTimeInterval(13200)
  let result = try #require(
    BurnRateCalculator.estimate(samples: samples, currentRemaining: 45, now: now))

  #expect(abs(result.ratePerHour - 20) < 1e-9)
  let depletion = try #require(result.depletion)
  #expect(abs(depletion.timeIntervalSince(now) - 8100) < 1e-6)

  let resetAtLastSample = [
    QuotaHistorySample(time: base, remaining: 20),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 100),
  ]
  #expect(
    BurnRateCalculator.estimate(
      samples: resetAtLastSample, currentRemaining: 80, now: base.addingTimeInterval(4000))
      == nil)
}

@Test func burnRateRejectsInsufficientSamplesShortSpanAndTinyConsumption() {
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  let now = base.addingTimeInterval(7200)

  #expect(BurnRateCalculator.estimate(samples: [], currentRemaining: 50, now: now) == nil)
  #expect(
    BurnRateCalculator.estimate(
      samples: [QuotaHistorySample(time: base, remaining: 80)], currentRemaining: 50, now: now)
      == nil)

  let tooShort = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(59), remaining: 20),
  ]
  #expect(BurnRateCalculator.estimate(samples: tooShort, currentRemaining: 10, now: now) == nil)

  let exactMinute = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(60), remaining: 79),
  ]
  #expect(
    BurnRateCalculator.estimate(samples: exactMinute, currentRemaining: 50, now: now) != nil)

  let belowThreshold = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 79.51),
  ]
  #expect(
    BurnRateCalculator.estimate(samples: belowThreshold, currentRemaining: 50, now: now) == nil)

  let atThreshold = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 79.5),
  ]
  #expect(
    BurnRateCalculator.estimate(samples: atThreshold, currentRemaining: 50, now: now) != nil)

  let tooSlow = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(10 * 3600), remaining: 79.5),
  ]
  #expect(BurnRateCalculator.estimate(samples: tooSlow, currentRemaining: 50, now: now) == nil)

  let slowThreshold = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(5 * 3600), remaining: 79.5),
  ]
  #expect(
    BurnRateCalculator.estimate(samples: slowThreshold, currentRemaining: 50, now: now) != nil)
}

@Test func burnRateHandlesZeroAndNegativeCurrentRemainingAtNow() throws {
  let base = Date(timeIntervalSince1970: 1_800_000_000)
  let samples = [
    QuotaHistorySample(time: base, remaining: 80),
    QuotaHistorySample(time: base.addingTimeInterval(3600), remaining: 60),
  ]
  let now = base.addingTimeInterval(5400)

  let zero = try #require(
    BurnRateCalculator.estimate(samples: samples, currentRemaining: 0, now: now))
  #expect(zero.ratePerHour == 20)
  #expect(zero.depletion == now)

  let negative = try #require(
    BurnRateCalculator.estimate(samples: samples, currentRemaining: -5, now: now))
  #expect(negative.depletion == now)
}

@Test func bucketDecodesLegacyJSONAndRoundTripsNewFields() throws {
  let resetDate = Date(timeIntervalSince1970: 1_800_000_000)
  let legacyData = try JSONEncoder().encode(
    LegacyBucketPayload(name: "5h", remaining: 66, reset: resetDate))
  let legacy = try JSONDecoder().decode(Bucket.self, from: legacyData)
  #expect(legacy.name == "5h")
  #expect(legacy.remaining == 66)
  #expect(legacy.reset == resetDate)
  #expect(legacy.burnRatePerHour == nil)
  #expect(legacy.estimatedDepletion == nil)

  let legacyWithoutReset = try JSONDecoder().decode(
    Bucket.self, from: Data(#"{"name":"7d","remaining":42}"#.utf8))
  #expect(legacyWithoutReset.reset == nil)
  #expect(legacyWithoutReset.burnRatePerHour == nil)
  #expect(legacyWithoutReset.estimatedDepletion == nil)

  let explicitNulls = try JSONDecoder().decode(
    Bucket.self,
    from: Data(
      #"{"name":"5h","remaining":10,"burnRatePerHour":null,"estimatedDepletion":null}"#.utf8)
  )
  #expect(explicitNulls.burnRatePerHour == nil)
  #expect(explicitNulls.estimatedDepletion == nil)

  let full = Bucket(
    "5h", 42.5, resetDate, burnRatePerHour: 7.25,
    estimatedDepletion: Date(timeIntervalSince1970: 1_800_036_000))
  let roundTrip = try JSONDecoder().decode(Bucket.self, from: JSONEncoder().encode(full))
  #expect(roundTrip == full)
  #expect(roundTrip.burnRatePerHour == 7.25)
  #expect(roundTrip.estimatedDepletion == full.estimatedDepletion)
}

@Test func quotaDecodesLegacyJSONAndRoundTripsNewFields() throws {
  let time = Date(timeIntervalSince1970: 1_800_000_000)
  let legacyPayload = LegacyQuotaPayload(
    id: "web-0", title: "Gemini Web", detail: "账号槽位 0",
    buckets: [.init(name: "5h", remaining: 74, reset: nil)], time: time)
  let legacy = try JSONDecoder().decode(
    Quota.self, from: JSONEncoder().encode(legacyPayload))

  #expect(legacy.id == "web-0")
  #expect(legacy.title == "Gemini Web")
  #expect(legacy.detail == "账号槽位 0")
  #expect(legacy.time == time)
  #expect(legacy.buckets.count == 1)
  #expect(legacy.buckets[0].name == "5h")
  #expect(legacy.buckets[0].remaining == 74)
  #expect(legacy.buckets[0].burnRatePerHour == nil)
  #expect(legacy.buckets[0].estimatedDepletion == nil)
  #expect(legacy.sourceTag == nil)
  #expect(legacy.accountId == nil)
  #expect(legacy.accountLabel == nil)
  #expect(legacy.isStale == false)

  let full = Quota(
    "web-1", "Gemini Web", "账号槽位 1 · Pro",
    [
      Bucket(
        "5h", 61.5, time.addingTimeInterval(3600), burnRatePerHour: 4.5,
        estimatedDepletion: time.addingTimeInterval(7200))
    ], time: time, sourceTag: "geminiWeb", accountId: "alt", accountLabel: "小号",
    isStale: true)
  let decoded = try JSONDecoder().decode(Quota.self, from: JSONEncoder().encode(full))
  #expect(decoded == full)
  #expect(decoded.sourceTag == "geminiWeb")
  #expect(decoded.accountId == "alt")
  #expect(decoded.accountLabel == "小号")
  #expect(decoded.isStale)
  #expect(decoded.buckets == full.buckets)
}

@Test func priceDecodesLegacyJSONAndRoundTripsBuiltinFlag() throws {
  let date = Date(timeIntervalSince1970: 1_700_000_000)
  let legacyData = try JSONEncoder().encode(
    LegacyPricePayload(
      model: "gpt-5.4", input: 2.5, read: 0.25, write: 0, output: 15, currency: "USD",
      date: date))
  let legacy = try JSONDecoder().decode(Price.self, from: legacyData)

  #expect(legacy.model == "gpt-5.4")
  #expect(legacy.input == 2.5)
  #expect(legacy.read == 0.25)
  #expect(legacy.write == 0)
  #expect(legacy.output == 15)
  #expect(legacy.currency == "USD")
  #expect(legacy.date == date)
  #expect(legacy.isBuiltin == false)

  let minimal = try JSONDecoder().decode(Price.self, from: Data("{}".utf8))
  #expect(minimal.model == "")
  #expect(minimal.date == Date(timeIntervalSince1970: 0))
  #expect(minimal.input == 0)
  #expect(minimal.read == 0)
  #expect(minimal.write == 0)
  #expect(minimal.output == 0)
  #expect(minimal.currency == "USD")
  #expect(minimal.isBuiltin == false)

  let full = Price(
    model: "custom-model", input: 1.25, read: 0.125, write: 2.5, output: 10, currency: "CNY",
    date: date, isBuiltin: true)
  let decoded = try JSONDecoder().decode(Price.self, from: JSONEncoder().encode(full))
  #expect(decoded == full)
  #expect(decoded.isBuiltin)
  #expect(decoded.id == full.id)
}
