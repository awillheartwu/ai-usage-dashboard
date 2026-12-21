import Foundation

public enum RemotePricing {
  public typealias Transport = @Sendable (URL, Int) async throws -> Data

  private static let liteLLM = URL(
    string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
  private static let sources = [
    (URL(string: "https://api.frankfurter.app/latest?from=USD&to=CNY")!, "Frankfurter (ECB)"),
    (URL(string: "https://open.er-api.com/v6/latest/USD")!, "open.er-api.com"),
  ]

  // Only follow HTTPS redirects within the source or to Frankfurter's new API host.
  private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      let origin = task.originalRequest?.url?.host
      guard let url = request.url, url.scheme == "https",
        (url.port == nil || url.port == 443),
        url.user == nil, url.password == nil,
        url.host == origin || (origin == "api.frankfurter.app" && url.host == "api.frankfurter.dev")
      else { return completionHandler(nil) }
      completionHandler(URLRequest(url: url))
    }
  }

  private static func download(_ url: URL, limit: Int) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(from: url)
    guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
      http.statusCode == 200 else { throw URLError(.badServerResponse) }
    guard http.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    return data
  }

  private static func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
      n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
    return n.doubleValue
  }

  static func prices(from data: Data) throws -> [Price] {
    guard let rows = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    let providers = ["openai", "anthropic", "google", "gemini", "deepseek"]
    var result = [String: Price]()
    for key in rows.keys.sorted() {
      let parts = key.lowercased().split(separator: "/", omittingEmptySubsequences: false)
      guard parts.count == 1 || (parts.count == 2 && providers.contains(String(parts[0]))),
        let last = parts.last, let row = rows[key] as? [String: Any] else { continue }
      let model = String(last)
      guard ["gpt-", "claude-", "gemini-", "deepseek-", "codex"].contains(where: model.hasPrefix)
        || ["o1", "o3", "o4"].contains(where: { model == $0 || model.hasPrefix($0 + "-") })
      else { continue }
      func cost(_ field: String, default fallback: Double? = nil) -> Double? {
        guard let raw = row[field] else { return fallback }
        guard let value = number(raw) else { return nil }
        let scaled = value * 1_000_000
        return scaled.isFinite ? scaled : nil
      }
      guard let input = cost("input_cost_per_token"), let output = cost("output_cost_per_token"),
        let read = cost("cache_read_input_token_cost", default: input),
        let write = cost("cache_creation_input_token_cost", default: input)
      else { continue }
      // Prefer canonical entries to provider aliases, regardless of JSON ordering.
      if parts.count == 1 || result[model] == nil {
        result[model] = Price(model: model, input: input, read: read, write: write, output: output)
      }
    }
    guard !result.isEmpty else { throw URLError(.cannotParseResponse) }
    return result.values.sorted { $0.model < $1.model }
  }

  public static func fetch(
    previous: RemotePricingSnapshot? = nil, fallbackRate: Double = 7.20,
    transport: Transport? = nil
  ) async throws -> RemotePricingSnapshot {
    func load(_ url: URL, limit: Int) async throws -> Data {
      guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
      let data = try await (transport ?? download)(url, limit)
      guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
      return data
    }
    let prices = try prices(from: await load(liteLLM, limit: 16 * 1024 * 1024))
    func snapshot(_ rate: Double, _ source: String) -> RemotePricingSnapshot {
      RemotePricingSnapshot(
        prices: prices, usdToCnyRate: rate, rateSource: source, pricingSource: "LiteLLM")
    }
    for (url, source) in sources {
      try Task.checkCancellation()
      guard let data = try? await load(url, limit: 256 * 1024),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let rates = json["rates"] as? [String: Any], let rate = number(rates["CNY"]),
        (1...20).contains(rate) else { continue }
      return snapshot(rate, source)
    }
    try Task.checkCancellation()
    if let rate = previous?.usdToCnyRate, (1...20).contains(rate), previous?.rateSource != "手动" {
      return snapshot(rate, "缓存")
    }
    return snapshot((1...20).contains(fallbackRate) ? fallbackRate : 7.20, "手动")
  }
}
