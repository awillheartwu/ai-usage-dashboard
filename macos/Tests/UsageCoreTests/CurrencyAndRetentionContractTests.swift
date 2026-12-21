import Foundation
import Testing

@testable import UsageCore

// MARK: - CurrencyConverter

@Test func currencyConverterConvertsPureAndMixedCurrencies() throws {
  let rate = 7.20

  let usdToUsd = try #require(
    CurrencyConverter.convert(["USD": 12.50], to: .usd, usdToCny: rate))
  #expect(abs(usdToUsd - 12.50) < 1e-9)

  let usdToCny = try #require(
    CurrencyConverter.convert(["USD": 12.50], to: .cny, usdToCny: rate))
  #expect(abs(usdToCny - 90.00) < 1e-9)

  let cnyToCny = try #require(
    CurrencyConverter.convert(["CNY": 72.00], to: .cny, usdToCny: rate))
  #expect(abs(cnyToCny - 72.00) < 1e-9)

  let cnyToUsd = try #require(
    CurrencyConverter.convert(["CNY": 72.00], to: .usd, usdToCny: rate))
  #expect(abs(cnyToUsd - 10.00) < 1e-9)

  // USD 2.00 + CNY 14.40 at 7.20 = USD 4.00 = CNY 28.80.
  let mixed = ["USD": 2.00, "CNY": 14.40]
  let mixedToUsd = try #require(
    CurrencyConverter.convert(mixed, to: .usd, usdToCny: rate))
  #expect(abs(mixedToUsd - 4.00) < 1e-9)

  let mixedToCny = try #require(
    CurrencyConverter.convert(mixed, to: .cny, usdToCny: rate))
  #expect(abs(mixedToCny - 28.80) < 1e-9)

  // A custom positive rate is honored for both conversion directions.
  let customRate = 7.30
  let customToUsd = try #require(
    CurrencyConverter.convert(["USD": 1.00, "CNY": 7.30], to: .usd, usdToCny: customRate))
  #expect(abs(customToUsd - 2.00) < 1e-9)
  let customToCny = try #require(
    CurrencyConverter.convert(["USD": 1.00, "CNY": 7.30], to: .cny, usdToCny: customRate))
  #expect(abs(customToCny - 14.60) < 1e-9)
}

@Test func currencyConverterFormatsSymbolsDecimalsAndPlaceholders() {
  let rate = 7.20

  #expect(CurrencyConverter.format(["USD": 12.50], display: .usd, usdToCny: rate) == "$12.50")
  #expect(CurrencyConverter.format(["USD": 1.50], display: .cny, usdToCny: rate) == "¥10.80")
  #expect(CurrencyConverter.format(["CNY": 72.00], display: .cny, usdToCny: rate) == "¥72.00")
  #expect(CurrencyConverter.format(["CNY": 7.20], display: .usd, usdToCny: rate) == "$1.00")

  let mixed = ["USD": 2.00, "CNY": 14.40]
  #expect(CurrencyConverter.format(mixed, display: .usd, usdToCny: rate) == "$4.00")
  #expect(CurrencyConverter.format(mixed, display: .cny, usdToCny: rate) == "¥28.80")

  // Values below one cent keep four decimal places instead of rounding to $0.00.
  #expect(CurrencyConverter.format(["USD": 0.0042], display: .usd, usdToCny: rate) == "$0.0042")
  #expect(CurrencyConverter.format(["CNY": 0.0042], display: .cny, usdToCny: rate) == "¥0.0042")
  #expect(CurrencyConverter.format(["USD": 0.0005], display: .cny, usdToCny: rate) == "¥0.0036")

  #expect(CurrencyConverter.convert(["USD": 0], to: .usd, usdToCny: rate) == 0)
  #expect(CurrencyConverter.convert(["CNY": 0], to: .cny, usdToCny: rate) == 0)
  #expect(CurrencyConverter.convert(["USD": 0, "CNY": 0], to: .cny, usdToCny: rate) == 0)
  #expect(CurrencyConverter.format(["USD": 0], display: .usd, usdToCny: rate) == "$0.00")
  #expect(CurrencyConverter.format(["CNY": 0], display: .cny, usdToCny: rate) == "¥0.00")
  #expect(CurrencyConverter.format(["USD": 0, "CNY": 0], display: .cny, usdToCny: rate) == "¥0.00")

  #expect(CurrencyConverter.convert([:], to: .usd, usdToCny: rate) == nil)
  #expect(CurrencyConverter.convert([:], to: .cny, usdToCny: rate) == nil)
  #expect(CurrencyConverter.format([:], display: .usd, usdToCny: rate) == "—")
  #expect(CurrencyConverter.format([:], display: .cny, usdToCny: rate) == "—")
  // Unknown currencies must not be silently misreported as USD or CNY.
  #expect(CurrencyConverter.convert(["EUR": 10.0], to: .usd, usdToCny: rate) == nil)
  #expect(CurrencyConverter.format(["EUR": 10.0], display: .cny, usdToCny: rate) == "—")
}

@Test func currencyConverterFallsBackToDefaultRateForInvalidExchangeRates() throws {
  for invalidRate in [0.0, -0.01, -7.20] {
    let usdToCny = try #require(
      CurrencyConverter.convert(["USD": 1.00], to: .cny, usdToCny: invalidRate))
    #expect(abs(usdToCny - 7.20) < 1e-9)

    let cnyToUsd = try #require(
      CurrencyConverter.convert(["CNY": 7.20], to: .usd, usdToCny: invalidRate))
    #expect(abs(cnyToUsd - 1.00) < 1e-9)

    #expect(
      CurrencyConverter.format(["USD": 1.00], display: .cny, usdToCny: invalidRate) == "¥7.20")
    #expect(
      CurrencyConverter.format(["CNY": 7.20], display: .usd, usdToCny: invalidRate) == "$1.00")
  }
}

// MARK: - DefaultPrices.effective(custom:synced:)

@Test func effectivePricesApplyCustomThenSyncedThenBuiltinPriorityCaseInsensitively() throws {
  let builtinForCustom = try #require(
    DefaultPrices.builtin.first { $0.model.lowercased() == "gpt-5.4" })
  let builtinForSynced = try #require(
    DefaultPrices.builtin.first { $0.model.lowercased() == "gemini-3-pro" })
  let builtinUntouched = try #require(
    DefaultPrices.builtin.first { $0.model.lowercased() == "deepseek-chat" })

  let customOverride = Price(
    model: "  GPT-5.4  ", input: 111, read: 11.1, write: 22.2, output: 333, currency: "USD")
  let customOnly = Price(
    model: "custom-only-model", input: 1, read: 0.1, write: 0.2, output: 2, currency: "USD")
  let syncedShadowedByCustom = Price(
    model: "gpt-5.4", input: 999, read: 99, write: 0, output: 999)
  let syncedOverrideBuiltin = Price(
    model: "  Gemini-3-Pro ", input: 22, read: 2.2, write: 4.4, output: 44, currency: "USD")
  let syncedOnly = Price(
    model: "synced-only-model", input: 3, read: 0.3, write: 0, output: 6)
  let syncedDuplicate = Price(
    model: "SYNCED-ONLY-MODEL", input: 777, read: 77, write: 0, output: 777)
  let syncedBlank = Price(
    model: "   ", input: 888, read: 88, write: 0, output: 888)

  let effective = DefaultPrices.effective(
    custom: [customOverride, customOnly],
    synced: [
      syncedShadowedByCustom, syncedOverrideBuiltin, syncedOnly, syncedDuplicate, syncedBlank,
    ])

  let normalizedModels = effective.map {
    $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
  let expectedPrefix = ["gpt-5.4", "custom-only-model", "gemini-3-pro", "synced-only-model"]
  #expect(Array(normalizedModels.prefix(4)) == expectedPrefix)

  let expectedBuiltins = DefaultPrices.builtin
    .filter {
      $0.model.lowercased() != builtinForCustom.model.lowercased()
        && $0.model.lowercased() != builtinForSynced.model.lowercased()
    }
    .map { $0.model.lowercased() }
  #expect(Array(normalizedModels.dropFirst(4)) == expectedBuiltins)
  #expect(effective.count == DefaultPrices.builtin.count + 2)
  #expect(Set(normalizedModels).count == normalizedModels.count)
  #expect(normalizedModels.allSatisfy { !$0.isEmpty })

  let byModel = Dictionary(
    uniqueKeysWithValues: zip(normalizedModels, effective))
  #expect(byModel["gpt-5.4"] == customOverride)
  #expect(byModel["custom-only-model"] == customOnly)
  #expect(byModel["gemini-3-pro"] == syncedOverrideBuiltin)
  #expect(byModel["synced-only-model"] == syncedOnly)
  #expect(byModel["deepseek-chat"] == builtinUntouched)
  #expect(!effective.contains { $0 == syncedShadowedByCustom })
  #expect(!effective.contains { $0 == syncedDuplicate })
  #expect(!effective.contains { $0 == syncedBlank })

  let builtins = effective.filter(\.isBuiltin)
  #expect(builtins.count == DefaultPrices.builtin.count - 2)
  #expect(builtins.contains(builtinUntouched))
  #expect(!builtins.contains { $0.model.lowercased() == "gpt-5.4" })
  #expect(!builtins.contains { $0.model.lowercased() == "gemini-3-pro" })
}

@Test func effectivePricesSupportSyncedOnlyAndEmptySources() throws {
  let syncedBuiltin = try #require(
    DefaultPrices.builtin.first { $0.model.lowercased() == "gpt-5.4" })
  let syncedOverride = Price(
    model: "GPT-5.4", input: 4.0, read: 0.4, write: 0, output: 20.0, currency: "USD")
  let syncedExtra = Price(
    model: "synced-extra", input: 0.5, read: 0.05, write: 0, output: 1.5)

  #expect(DefaultPrices.effective(custom: []) == DefaultPrices.builtin)
  #expect(DefaultPrices.effective(custom: [], synced: []) == DefaultPrices.builtin)

  let syncedOnly = DefaultPrices.effective(custom: [], synced: [syncedOverride, syncedExtra])
  #expect(syncedOnly.first == syncedOverride)
  #expect(syncedOnly.dropFirst().first == syncedExtra)
  #expect(syncedOnly.count == DefaultPrices.builtin.count + 1)
  #expect(!syncedOnly.contains(syncedBuiltin))
  #expect(syncedOnly.contains { $0.model.lowercased() == "gemini-3-pro" && $0.isBuiltin })

  let customOverride = Price(
    model: "gpt-5.4", input: 9.0, read: 0.9, write: 0, output: 90.0)
  let layered = DefaultPrices.effective(
    custom: [customOverride], synced: [syncedOverride, syncedExtra])
  #expect(layered.count == DefaultPrices.builtin.count + 1)
  #expect(layered.first == customOverride)
  #expect(!layered.contains(syncedOverride))
  #expect(layered.contains(syncedExtra))
}

// MARK: - DisplayCurrency / RetentionPeriod

@Test func displayCurrencyHasExpectedValuesLabelsAndSymbols() {
  #expect(DisplayCurrency.allCases == [.usd, .cny])

  #expect(DisplayCurrency.usd.rawValue == "USD")
  #expect(DisplayCurrency.cny.rawValue == "CNY")

  #expect(DisplayCurrency.usd.label == "$ USD")
  #expect(DisplayCurrency.cny.label == "¥ 人民币")

  #expect(DisplayCurrency.usd.symbol == "$")
  #expect(DisplayCurrency.cny.symbol == "¥")

  for currency in DisplayCurrency.allCases {
    #expect(currency.id == currency)
  }
}

@Test func retentionPeriodHasExpectedValuesAndLabels() {
  #expect(RetentionPeriod.allCases == [.days90, .days180, .days365, .forever])

  #expect(RetentionPeriod.days90.rawValue == 90)
  #expect(RetentionPeriod.days180.rawValue == 180)
  #expect(RetentionPeriod.days365.rawValue == 365)
  #expect(RetentionPeriod.forever.rawValue == 0)

  #expect(RetentionPeriod.days90.label == "90 天")
  #expect(RetentionPeriod.days180.label == "180 天")
  #expect(RetentionPeriod.days365.label == "365 天")
  #expect(RetentionPeriod.forever.label == "永久保留")

  for period in RetentionPeriod.allCases {
    #expect(period.id == period.rawValue)
  }
}

// MARK: - RemotePricingSnapshot Codable

@Test func remotePricingSnapshotRoundTripsThroughCodable() throws {
  let updatedAt = Date(timeIntervalSince1970: 1_800_000_000.5)
  let prices = [
    Price(
      model: "gpt-5.4", input: 2.50, read: 0.25, write: 0, output: 15.00,
      currency: "USD", date: Date(timeIntervalSince1970: 1_700_000_000), isBuiltin: false),
    Price(
      model: "deepseek-chat", input: 2.00, read: 0.20, write: 0, output: 3.00,
      currency: "CNY", date: Date(timeIntervalSince1970: 1_700_000_100), isBuiltin: true),
  ]
  let snapshot = RemotePricingSnapshot(
    prices: prices, usdToCnyRate: 7.2345, rateSource: "Frankfurter (ECB)",
    pricingSource: "LiteLLM model_prices_and_context_window.json", updatedAt: updatedAt)

  let data = try JSONEncoder().encode(snapshot)
  let decoded = try JSONDecoder().decode(RemotePricingSnapshot.self, from: data)

  #expect(decoded == snapshot)
  #expect(decoded.prices.count == 2)
  #expect(decoded.prices[0].model == "gpt-5.4")
  #expect(decoded.prices[0].input == 2.50)
  #expect(decoded.prices[0].read == 0.25)
  #expect(decoded.prices[0].output == 15.00)
  #expect(decoded.prices[0].currency == "USD")
  #expect(decoded.prices[0].isBuiltin == false)
  #expect(decoded.prices[1].model == "deepseek-chat")
  #expect(decoded.prices[1].currency == "CNY")
  #expect(decoded.prices[1].isBuiltin == true)
  #expect(decoded.usdToCnyRate == snapshot.usdToCnyRate)
  #expect(decoded.rateSource == snapshot.rateSource)
  #expect(decoded.pricingSource == snapshot.pricingSource)
  #expect(decoded.updatedAt == snapshot.updatedAt)
}
