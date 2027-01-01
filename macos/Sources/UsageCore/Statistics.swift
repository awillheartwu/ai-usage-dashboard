import Foundation

public struct Price: Codable, Sendable, Identifiable, Equatable {
  public var id = UUID()
  public var model = ""
  public var date = Date(timeIntervalSince1970: 0)
  public var input = 0.0, read = 0.0, write = 0.0, output = 0.0
  public var currency = "USD"
  public var isBuiltin = false

  enum CodingKeys: String, CodingKey {
    case id, model, date, input, read, write, output, currency, isBuiltin
  }

  public init() {}

  public init(
    model: String, input: Double, read: Double, write: Double = 0, output: Double,
    currency: String = "USD", date: Date = Date(timeIntervalSince1970: 0), isBuiltin: Bool = false
  ) {
    self.model = model
    self.input = input
    self.read = read
    self.write = write
    self.output = output
    self.currency = currency
    self.date = date
    self.isBuiltin = isBuiltin
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date(timeIntervalSince1970: 0)
    input = try c.decodeIfPresent(Double.self, forKey: .input) ?? 0
    read = try c.decodeIfPresent(Double.self, forKey: .read) ?? 0
    write = try c.decodeIfPresent(Double.self, forKey: .write) ?? 0
    output = try c.decodeIfPresent(Double.self, forKey: .output) ?? 0
    currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
    isBuiltin = try c.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
  }

  private static func matchesCandidate(_ lhs: String, candidate rhs: String) -> Bool {
    lhs == rhs || rhs.hasPrefix(lhs + "-") || rhs.hasPrefix(lhs + ".") || rhs.hasPrefix(lhs + "/")
  }

  static func strippedProviderTail(_ lower: String) -> String? {
    guard let slash = lower.lastIndex(of: "/") else { return nil }
    let prefix = lower[..<slash]
    let tail = lower[lower.index(after: slash)...]
    guard !prefix.isEmpty, !tail.isEmpty else { return nil }
    return String(tail)
  }

  public func matches(model name: String) -> Bool {
    if model == name { return true }
    let lhs = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let rhs = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lhs.isEmpty else { return false }
    if Self.matchesCandidate(lhs, candidate: rhs) { return true }
    if !lhs.contains("/"), let tail = Self.strippedProviderTail(rhs) {
      return Self.matchesCandidate(lhs, candidate: tail)
    }
    return false
  }

  public func amount(_ e: Event) -> Double? {
    amount(input: e.input, cached: e.cached, output: e.output, write: e.write)
  }

  public func amount(input: Int, cached: Int?, output: Int, write: Int?) -> Double? {
    guard let cached, cached >= 0, let plain = Int(exactly: input - cached),
      plain >= (write ?? 0)
    else { return nil }
    let creation = write ?? 0
    return
      (Double(plain - creation) * self.input + Double(cached) * read + Double(creation) * self.write
        + Double(output) * self.output) / 1_000_000
  }
}

public enum DefaultPrices {
  public static let builtin: [Price] = [
    Price(model: "gpt-5.4", input: 2.50, read: 0.25, output: 15.00, isBuiltin: true),
    Price(model: "gpt-5.3-codex", input: 1.75, read: 0.175, output: 14.00, isBuiltin: true),
    Price(model: "gpt-5.2-codex", input: 1.75, read: 0.175, output: 14.00, isBuiltin: true),
    Price(model: "gpt-5-codex", input: 1.25, read: 0.125, output: 10.00, isBuiltin: true),
    Price(model: "gpt-5", input: 1.25, read: 0.125, output: 10.00, isBuiltin: true),
    Price(model: "gpt-4.1", input: 2.00, read: 0.50, output: 8.00, isBuiltin: true),
    Price(model: "o3", input: 2.00, read: 0.50, output: 8.00, isBuiltin: true),
    Price(model: "o4-mini", input: 1.10, read: 0.275, output: 4.40, isBuiltin: true),
    // Family estimates, overridable by synced or custom prices.
    Price(model: "claude-opus-5-6", input: 15.00, read: 1.50, write: 18.75, output: 75.00, isBuiltin: true),
    Price(model: "claude-sonnet-5-6", input: 3.00, read: 0.30, write: 3.75, output: 15.00, isBuiltin: true),
    Price(model: "claude-haiku-5-5", input: 0.80, read: 0.08, write: 1.00, output: 4.00, isBuiltin: true),
    Price(model: "claude-opus-4-6", input: 15.00, read: 1.50, write: 18.75, output: 75.00, isBuiltin: true),
    Price(model: "claude-opus-4-5", input: 15.00, read: 1.50, write: 18.75, output: 75.00, isBuiltin: true),
    Price(model: "claude-sonnet-4-6", input: 3.00, read: 0.30, write: 3.75, output: 15.00, isBuiltin: true),
    Price(model: "claude-sonnet-4-5", input: 3.00, read: 0.30, write: 3.75, output: 15.00, isBuiltin: true),
    Price(model: "claude-haiku-4-5", input: 0.80, read: 0.08, write: 1.00, output: 4.00, isBuiltin: true),
    Price(model: "gemini-3-pro", input: 2.00, read: 0.20, output: 12.00, isBuiltin: true),
    Price(model: "gemini-3-flash", input: 0.50, read: 0.05, output: 3.00, isBuiltin: true),
    Price(model: "gemini-2.5-pro", input: 1.25, read: 0.125, output: 10.00, isBuiltin: true),
    Price(model: "gemini-2.5-flash", input: 0.30, read: 0.03, output: 2.50, isBuiltin: true),
    Price(model: "deepseek-chat", input: 0.28, read: 0.028, output: 0.42, isBuiltin: true),
    Price(model: "deepseek-reasoner", input: 0.28, read: 0.028, output: 0.42, isBuiltin: true),
  ]

  public static func effective(custom: [Price], synced: [Price] = []) -> [Price] {
    var seen = Set<String>()
    var merged = [Price]()
    for p in custom {
      let key = p.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !key.isEmpty else { continue }
      seen.insert(key)
      merged.append(p)
    }
    for p in synced {
      let key = p.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !key.isEmpty, !seen.contains(key) else { continue }
      seen.insert(key)
      merged.append(p)
    }
    for p in builtin {
      let key = p.model.lowercased()
      if !seen.contains(key) {
        merged.append(p)
      }
    }
    return merged
  }
}

public struct RemotePricingSnapshot: Codable, Sendable, Equatable {
  public var prices: [Price]
  public var usdToCnyRate: Double
  public var rateSource: String
  public var pricingSource: String
  public var updatedAt: Date

  public init(
    prices: [Price], usdToCnyRate: Double, rateSource: String, pricingSource: String,
    updatedAt: Date = Date()
  ) {
    self.prices = prices
    self.usdToCnyRate = usdToCnyRate
    self.rateSource = rateSource
    self.pricingSource = pricingSource
    self.updatedAt = updatedAt
  }
}

public enum CurrencyConverter {
  public static func convert(
    _ costs: [String: Double], to target: DisplayCurrency, usdToCny: Double
  ) -> Double? {
    guard !costs.isEmpty else { return nil }
    let rate = usdToCny > 0.1 ? usdToCny : 7.20
    var total = 0.0
    var matched = false
    for (currency, amount) in costs {
      let code = currency.uppercased()
      switch (code, target) {
      case ("USD", .usd), ("CNY", .cny), ("RMB", .cny):
        total += amount
        matched = true
      case ("USD", .cny):
        total += amount * rate
        matched = true
      case ("CNY", .usd), ("RMB", .usd):
        total += amount / rate
        matched = true
      default:
        continue
      }
    }
    return matched ? total : nil
  }

  public static func format(
    _ costs: [String: Double], display: DisplayCurrency, usdToCny: Double
  ) -> String {
    guard let amount = convert(costs, to: display, usdToCny: usdToCny) else { return "—" }
    let sym = display.symbol
    if amount == 0 { return "\(sym)0.00" }
    if amount < 0.01 { return String(format: "%@%.4f", sym, amount) }
    return String(format: "%@%.2f", sym, amount)
  }
}

public struct ModelBreakdown: Sendable, Identifiable, Equatable {
  public var id: String { "\(provider)::\(model)" }
  public var provider: String
  public var model: String
  public var count: Int
  public var input: Int
  public var cached: Int
  public var missed: Int
  public var output: Int
  public var hitRate: Double?
  public var costs: [String: Double]
  public var fees: String

  public init(
    provider: String, model: String, count: Int, input: Int, cached: Int, missed: Int, output: Int,
    hitRate: Double?, costs: [String: Double], fees: String
  ) {
    self.provider = provider
    self.model = model
    self.count = count
    self.input = input
    self.cached = cached
    self.missed = missed
    self.output = output
    self.hitRate = hitRate
    self.costs = costs
    self.fees = fees
  }
}

public struct TrendPoint: Sendable, Identifiable, Equatable {
  public var id: Date { bucket }
  public var bucket: Date
  public var input: Int
  public var output: Int
  public var count: Int

  public init(bucket: Date, input: Int, output: Int, count: Int) {
    self.bucket = bucket
    self.input = input
    self.output = output
    self.count = count
  }
}

public struct PerformanceRow: Sendable, Identifiable, Equatable {
  public var id: String { "\(provider)::\(model)" }
  public var provider: String
  public var model: String
  public var samples: Int
  public var durationP50: Double?
  public var durationP95: Double?
  public var ttftP50: Double?
  public var avgTPS: Double?

  public init(
    provider: String, model: String, samples: Int, durationP50: Double?, durationP95: Double?,
    ttftP50: Double?, avgTPS: Double?
  ) {
    self.provider = provider
    self.model = model
    self.samples = samples
    self.durationP50 = durationP50
    self.durationP95 = durationP95
    self.ttftP50 = ttftP50
    self.avgTPS = avgTPS
  }
}

public struct RequestsPage: Sendable, Equatable {
  public var items: [Event]
  public var totalCount: Int
  public var page: Int
  public var pageSize: Int

  public init(items: [Event] = [], totalCount: Int = 0, page: Int = 0, pageSize: Int = 50) {
    self.items = items
    self.totalCount = totalCount
    self.page = page
    self.pageSize = pageSize
  }

  public var totalPages: Int { max(1, (totalCount + max(1, pageSize) - 1) / max(1, pageSize)) }
}

public struct AnalyticsSnapshot: Sendable, Equatable {
  public var summary: Summary
  public var models: [ModelBreakdown]
  public var trend: [TrendPoint]
  public var perf: [PerformanceRow]
  public var providers: [String: Summary]
  public var accounts: [String]
  public var modelNames: [String]

  public init(
    summary: Summary = Summary([]), models: [ModelBreakdown] = [], trend: [TrendPoint] = [],
    perf: [PerformanceRow] = [], providers: [String: Summary] = [:], accounts: [String] = [],
    modelNames: [String] = []
  ) {
    self.summary = summary
    self.models = models
    self.trend = trend
    self.perf = perf
    self.providers = providers
    self.accounts = accounts
    self.modelNames = modelNames
  }

  public static func compute(
    events: [Event], range: TimeRange = .day7, prices: [Price] = []
  ) -> AnalyticsSnapshot {
    var acc = AnalyticsAccumulator(range: range, prices: prices)
    for e in events {
      acc.include(e)
    }
    return acc.finalize()
  }
}

public struct PriceIndex: Sendable {
  private struct PrefixEntry: Sendable {
    let lower: String
    let dash: String
    let dot: String
    let slash: String
    let price: Price
  }

  private struct ResolvedBucket: Sendable {
    let exact: [Price]
    let tailExact: [Price]
    let matched: [Price]
    let alwaysExact: Price?
    let alwaysTailExact: Price?
    let alwaysMatched: Price?
  }

  private let exactByRaw: [String: [Price]]
  private let exactByLower: [String: [Price]]
  private let prefixes: [PrefixEntry]
  private var cache: [String: ResolvedBucket] = [:]

  public init(_ prices: [Price]) {
    let sorted = prices.sorted { $0.date > $1.date }
    var rawMap = [String: [Price]]()
    var lowerMap = [String: [Price]]()
    var prefixList = [PrefixEntry]()
    rawMap.reserveCapacity(sorted.count)
    lowerMap.reserveCapacity(sorted.count)
    prefixList.reserveCapacity(sorted.count)
    for p in sorted {
      rawMap[p.model, default: []].append(p)
      let lower = p.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !lower.isEmpty else { continue }
      lowerMap[lower, default: []].append(p)
      prefixList.append(
        PrefixEntry(lower: lower, dash: lower + "-", dot: lower + ".", slash: lower + "/", price: p)
      )
    }
    exactByRaw = rawMap
    exactByLower = lowerMap
    prefixes = prefixList
  }

  private mutating func bucket(for model: String) -> ResolvedBucket {
    if let hit = cache[model] { return hit }
    let exact = exactByRaw[model] ?? []
    let rhs = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let tail = Price.strippedProviderTail(rhs)
    let tailExact: [Price] = tail.flatMap { exactByLower[$0] } ?? []
    var matched = [Price]()
    if !rhs.isEmpty {
      // Preserve exactRates descending-date order across lower-exact and prefix matches,
      // including provider-prefixed names such as "deepseek/deepseek-flash" -> "deepseek-flash".
      for entry in prefixes {
        let directMatch =
          entry.lower == rhs || rhs.hasPrefix(entry.dash) || rhs.hasPrefix(entry.dot)
          || rhs.hasPrefix(entry.slash)
        let tailMatch: Bool = {
          guard !directMatch, !entry.lower.contains("/"), let tail else { return false }
          return entry.lower == tail || tail.hasPrefix(entry.dash) || tail.hasPrefix(entry.dot)
            || tail.hasPrefix(entry.slash)
        }()
        if directMatch || tailMatch {
          matched.append(entry.price)
        }
      }
    }
    let epoch = Date(timeIntervalSince1970: 0)
    let alwaysExact: Price? =
      exact.first.flatMap { $0.date <= epoch ? $0 : nil }
    let alwaysTailExact: Price? =
      alwaysExact == nil ? tailExact.first.flatMap { $0.date <= epoch ? $0 : nil } : nil
    let alwaysMatched: Price? =
      (alwaysExact == nil && alwaysTailExact == nil)
      ? matched.first.flatMap { $0.date <= epoch ? $0 : nil } : nil
    let resolved = ResolvedBucket(
      exact: exact, tailExact: tailExact, matched: matched,
      alwaysExact: alwaysExact, alwaysTailExact: alwaysTailExact, alwaysMatched: alwaysMatched)
    cache[model] = resolved
    return resolved
  }

  public mutating func match(model: String, at time: Date) -> Price? {
    let b = bucket(for: model)
    if let p = b.alwaysExact, p.date <= time { return p }
    if !b.exact.isEmpty, let p = b.exact.first(where: { $0.date <= time }) {
      return p
    }
    if let p = b.alwaysTailExact, p.date <= time { return p }
    if !b.tailExact.isEmpty, let p = b.tailExact.first(where: { $0.date <= time }) {
      return p
    }
    if let p = b.alwaysMatched, p.date <= time { return p }
    return b.matched.first(where: { $0.date <= time })
  }
}

public struct AnalyticsAccumulator: Sendable {
  private struct ModelKey: Hashable {
    let provider: String
    let model: String
  }

  private struct ModelAgg {
    var summary = Summary([])
    var durations: [Double] = []
    var ttfts: [Double] = []
    var tpsSum: Double = 0
    var tpsCount: Int = 0
  }

  private struct TrendAgg {
    var input: Int = 0
    var output: Int = 0
    var count: Int = 0
  }

  private let hourly: Bool
  private let cal: Calendar
  private var priceIndex: PriceIndex
  private var summary = Summary([])
  private var byProvider: [String: Summary] = [:]
  private var byModel: [ModelKey: ModelAgg] = [:]
  private var trendMap: [Date: TrendAgg] = [:]
  private var bucketCache: [Int64: Date] = [:]
  private var accountsSet: Set<String> = []
  private var modelNamesSet: Set<String> = []

  public init(range: TimeRange = .day7, prices: [Price] = []) {
    hourly = range == .hour1 || range == .hour5 || range == .day1
    cal = Calendar.current
    priceIndex = PriceIndex(prices)
  }

  private mutating func trendBucket(for time: Date) -> Date {
    let ts = time.timeIntervalSince1970
    // Cache by 15-minute epoch slot (all global timezones are multiples of 15 min) so Calendar
    // is invoked at most once per 15-min window while remaining exact in every timezone & DST.
    let slot = Int64(floor(ts / 900.0))
    if let cached = bucketCache[slot] { return cached }
    let bucket: Date
    if hourly {
      let comps = cal.dateComponents([.year, .month, .day, .hour], from: time)
      bucket = cal.date(from: comps) ?? time
    } else {
      bucket = cal.startOfDay(for: time)
    }
    bucketCache[slot] = bucket
    return bucket
  }

  public mutating func include(_ e: Event) {
    include(
      time: e.time, provider: e.provider, model: e.model, account: e.account,
      input: e.input, cached: e.cached, output: e.output, write: e.write,
      duration: e.duration, first: e.first, cost: e.cost, currency: e.currency)
  }

  public mutating func include(
    time: Date, provider: String, model: String, account: String?,
    input: Int, cached: Int?, output: Int, write: Int?,
    duration: Int?, first: Int?, cost: Double?, currency: String?
  ) {
    accountsSet.insert(account ?? "未知")
    modelNamesSet.insert(model)

    // Compute matched price & fee ONCE across summary, provider, and model buckets.
    var resolvedCost: Double?
    var resolvedCurrency: String?
    if input > 0 || output > 0 {
      if let price = priceIndex.match(model: model, at: time),
        let amount = price.amount(input: input, cached: cached, output: output, write: write)
      {
        resolvedCost = amount
        resolvedCurrency = price.currency
      } else if let cost, let currency {
        resolvedCost = cost
        resolvedCurrency = currency
      }
    }

    summary.includeResolved(
      input: input, cached: cached, output: output, cost: resolvedCost, currency: resolvedCurrency)

    var providerSum = byProvider[provider] ?? Summary([])
    providerSum.includeResolved(
      input: input, cached: cached, output: output, cost: resolvedCost, currency: resolvedCurrency)
    byProvider[provider] = providerSum

    let key = ModelKey(provider: provider, model: model)
    var agg = byModel[key] ?? ModelAgg()
    agg.summary.includeResolved(
      input: input, cached: cached, output: output, cost: resolvedCost, currency: resolvedCurrency)
    if let d = duration, d > 0 {
      agg.durations.append(Double(d))
      if output > 0 {
        let streamMs = max(1, d - (first ?? 0))
        agg.tpsSum += Double(output) / (Double(streamMs) / 1000.0)
        agg.tpsCount += 1
      }
    }
    if let f = first, f >= 0 {
      agg.ttfts.append(Double(f))
    }
    byModel[key] = agg

    let bucket = trendBucket(for: time)
    var t = trendMap[bucket] ?? TrendAgg()
    t.input += input
    t.output += output
    t.count += 1
    trendMap[bucket] = t
  }

  public func finalize() -> AnalyticsSnapshot {
    let models = byModel.map { key, agg -> ModelBreakdown in
      let s = agg.summary
      let missed = max(0, s.denominator - s.hits)
      return ModelBreakdown(
        provider: key.provider, model: key.model, count: s.count, input: s.input,
        cached: s.hits, missed: missed, output: s.output, hitRate: s.ratio,
        costs: s.costs, fees: s.fees)
    }
    .sorted {
      if $0.input != $1.input { return $0.input > $1.input }
      return $0.id < $1.id
    }

    let trend = trendMap.map { bucket, agg in
      TrendPoint(bucket: bucket, input: agg.input, output: agg.output, count: agg.count)
    }.sorted { $0.bucket < $1.bucket }

    func percentile(_ values: [Double], _ p: Double) -> Double? {
      guard !values.isEmpty else { return nil }
      let s = values.sorted()
      return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    let perf = byModel.compactMap { key, agg -> PerformanceRow? in
      guard !agg.durations.isEmpty || !agg.ttfts.isEmpty else { return nil }
      let avgTPS = agg.tpsCount > 0 ? agg.tpsSum / Double(agg.tpsCount) : nil
      return PerformanceRow(
        provider: key.provider, model: key.model,
        samples: max(agg.durations.count, agg.ttfts.count),
        durationP50: percentile(agg.durations, 0.5),
        durationP95: percentile(agg.durations, 0.95),
        ttftP50: percentile(agg.ttfts, 0.5),
        avgTPS: avgTPS)
    }
    .sorted {
      if $0.samples != $1.samples { return $0.samples > $1.samples }
      return $0.id < $1.id
    }

    return AnalyticsSnapshot(
      summary: summary, models: models, trend: trend, perf: perf, providers: byProvider,
      accounts: accountsSet.sorted(), modelNames: modelNamesSet.sorted())
  }
}

public struct Summary: Sendable, Equatable {
  public var input = 0, output = 0, hits = 0, denominator = 0, measured = 0, count = 0, unpriced = 0
  public var costs: [String: Double] = [:]
  public var missed: Int { max(0, denominator - hits) }
  public var ratio: Double? { denominator > 0 ? Double(hits) / Double(denominator) : nil }
  public var fees: String {
    costs.keys.sorted().map { "\($0) " + String(format: "%.3f", costs[$0] ?? 0) }.joined(
      separator: " · ")
  }
  public init(_ events: [Event], prices: [Price] = []) {
    var index = PriceIndex(prices)
    for e in events { include(e, index: &index) }
  }
  mutating func include(_ e: Event, rates exactRates: [Price]) {
    var index = PriceIndex(exactRates)
    include(e, index: &index)
  }
  mutating func include(_ e: Event, index: inout PriceIndex) {
    var resolvedCost: Double?
    var resolvedCurrency: String?
    if e.input > 0 || e.output > 0 {
      if let price = index.match(model: e.model, at: e.time), let cost = price.amount(e) {
        resolvedCost = cost
        resolvedCurrency = price.currency
      } else if let cost = e.cost, let currency = e.currency {
        resolvedCost = cost
        resolvedCurrency = currency
      }
    }
    includeResolved(
      input: e.input, cached: e.cached, output: e.output,
      cost: resolvedCost, currency: resolvedCurrency)
  }
  mutating func includeResolved(
    input: Int, cached: Int?, output: Int, cost: Double?, currency: String?
  ) {
    count += 1
    guard input > 0 || output > 0 else { return }
    measured += 1
    self.input += input
    self.output += output
    if let hit = cached {
      hits += hit
      denominator += input
    }
    if let cost, let currency {
      costs[currency, default: 0] += cost
    } else {
      unpriced += 1
    }
  }
}
