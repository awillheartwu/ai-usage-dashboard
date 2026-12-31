import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
  let date: Date
  var snapshot: Payload?
}

struct Payload: Decodable {
  let threshold: Double?
  let quotas: [Quota]
  let count: Int
  let input: Int
  let date: Date
}

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: Date()) }
  func read() -> Entry {
    let now = Date()
    guard let file = WidgetSnapshotFile.url(),
      let data = try? Data(contentsOf: file),
      let payload = try? JSONDecoder().decode(Payload.self, from: data)
    else { return Entry(date: now) }
    return Entry(date: now, snapshot: payload)
  }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(read())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [read()], policy: .after(Date().addingTimeInterval(1800))))
  }
}

// MARK: - Widget Brand & Formatting Helpers

private enum WidgetBrand: Sendable {
  case codex
  case claude
  case antigravity
  case gemini
  case deepseek
  case other

  static func from(_ quota: Quota) -> WidgetBrand {
    let id = quota.id.lowercased()
    let title = quota.title.lowercased()
    if id == "codex" || id.hasPrefix("codex-") || title.contains("codex") {
      return .codex
    }
    if id == "agy" || id.hasPrefix("agy-") || id.hasPrefix("manager-")
      || title.contains("antigravity")
    {
      return .antigravity
    }
    if id == "claude" || id.hasPrefix("claude-") || title.contains("claude") {
      return .claude
    }
    if id == "web" || id.hasPrefix("web-") || id.hasPrefix("cache-") || title.contains("gemini") {
      return .gemini
    }
    if id == "deepseek" || id.hasPrefix("deepseek-") || title.contains("deepseek") {
      return .deepseek
    }
    return .other
  }

  var symbolName: String {
    switch self {
    case .codex: "chevron.left.forwardslash.chevron.right"
    case .claude: "asterisk"
    case .antigravity: "sparkles"
    case .gemini: "globe"
    case .deepseek: "yensign"
    case .other: "cpu"
    }
  }

  func accentColor(for scheme: ColorScheme) -> Color {
    switch self {
    case .codex:
      scheme == .dark
        ? Color(red: 0.18, green: 0.83, blue: 0.75)
        : Color(red: 0.05, green: 0.58, blue: 0.53)
    case .claude:
      scheme == .dark
        ? Color(red: 0.91, green: 0.55, blue: 0.43)
        : Color(red: 0.85, green: 0.47, blue: 0.34)
    case .antigravity:
      scheme == .dark
        ? Color(red: 0.58, green: 0.56, blue: 0.99)
        : Color(red: 0.34, green: 0.31, blue: 0.87)
    case .gemini:
      scheme == .dark
        ? Color(red: 0.35, green: 0.69, blue: 1.0)
        : Color(red: 0.15, green: 0.45, blue: 0.92)
    case .deepseek:
      scheme == .dark
        ? Color(red: 0.38, green: 0.65, blue: 0.98)
        : Color(red: 0.14, green: 0.39, blue: 0.88)
    case .other:
      scheme == .dark ? Color(white: 0.72) : Color(white: 0.38)
    }
  }

  var barGradient: LinearGradient {
    switch self {
    case .codex:
      LinearGradient(
        colors: [Color(red: 0.05, green: 0.58, blue: 0.53), Color(red: 0.18, green: 0.83, blue: 0.75)],
        startPoint: .leading, endPoint: .trailing)
    case .claude:
      LinearGradient(
        colors: [Color(red: 0.85, green: 0.47, blue: 0.34), Color(red: 0.94, green: 0.62, blue: 0.49)],
        startPoint: .leading, endPoint: .trailing)
    case .antigravity:
      LinearGradient(
        colors: [Color(red: 0.39, green: 0.40, blue: 0.95), Color(red: 0.58, green: 0.43, blue: 0.98)],
        startPoint: .leading, endPoint: .trailing)
    case .gemini:
      LinearGradient(
        colors: [Color(red: 0.20, green: 0.50, blue: 0.96), Color(red: 0.22, green: 0.76, blue: 0.97)],
        startPoint: .leading, endPoint: .trailing)
    case .deepseek:
      LinearGradient(
        colors: [Color(red: 0.15, green: 0.39, blue: 0.92), Color(red: 0.22, green: 0.74, blue: 0.97)],
        startPoint: .leading, endPoint: .trailing)
    case .other:
      LinearGradient(
        colors: [Color.secondary, Color.secondary.opacity(0.75)],
        startPoint: .leading, endPoint: .trailing)
    }
  }
}

private struct BalanceSummary: Sendable {
  let isAvailable: Bool
  let primaryAmount: String
  let secondaryAmounts: [String]
  let breakdown: String?
  let symbolName: String

  static func parse(_ detail: String) -> BalanceSummary {
    let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.components(separatedBy: " · ")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let isAvailable = !(parts.first?.contains("不足") ?? false)
    let balanceParts = parts.filter { $0 != "可用" && $0 != "余额不足" }

    guard let first = balanceParts.first else {
      return BalanceSummary(
        isAvailable: isAvailable,
        primaryAmount: trimmed.isEmpty ? "—" : trimmed,
        secondaryAmounts: [],
        breakdown: nil,
        symbolName: "creditcard"
      )
    }

    func prettifyCurrency(_ raw: String) -> String {
      let base = raw.components(separatedBy: "（").first?
        .components(separatedBy: "(").first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? raw
      if base.hasPrefix("CNY ") { return "¥" + base.dropFirst(4) }
      if base.hasPrefix("USD ") { return "$" + base.dropFirst(4) }
      return base
    }

    func extractBreakdown(_ raw: String) -> String? {
      if let open = raw.firstIndex(of: "（"), let close = raw.lastIndex(of: "）"), open < close {
        return String(raw[raw.index(after: open)..<close])
          .replacingOccurrences(of: "，", with: " · ")
          .replacingOccurrences(of: ", ", with: " · ")
      }
      if let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")"), open < close {
        return String(raw[raw.index(after: open)..<close])
          .replacingOccurrences(of: "，", with: " · ")
          .replacingOccurrences(of: ", ", with: " · ")
      }
      return nil
    }

    let primary = prettifyCurrency(first)
    let secondary = balanceParts.dropFirst().map(prettifyCurrency)
    let breakdown = extractBreakdown(first)
    let symbol: String
    if primary.hasPrefix("¥") {
      symbol = "yensign"
    } else if primary.hasPrefix("$") {
      symbol = "dollarsign"
    } else {
      symbol = "creditcard"
    }

    return BalanceSummary(
      isAvailable: isAvailable,
      primaryAmount: primary,
      secondaryAmounts: secondary,
      breakdown: breakdown,
      symbolName: symbol
    )
  }
}

private enum WidgetFormat {
  static func clampedPercent(_ remaining: Double) -> Int {
    Int(min(100, max(0, remaining)).rounded())
  }

  static func clock(_ date: Date) -> String {
    let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
  }

  static func resetLabel(_ reset: Date?, relativeTo reference: Date) -> String? {
    guard let reset else { return nil }
    let delta = reset.timeIntervalSince(reference)
    guard delta > 0 else { return nil }
    if delta < 24 * 3600 {
      return "\(clock(reset)) 重置"
    }
    let comps = Calendar.current.dateComponents([.month, .day], from: reset)
    return "\(comps.month ?? 1)/\(comps.day ?? 1) 重置"
  }

  static func compactTokens(_ value: Int) -> String {
    let absVal = Double(abs(value))
    let sign = value < 0 ? "-" : ""
    if absVal >= 1_000_000_000 {
      return "\(sign)\(String(format: "%.1fB", absVal / 1_000_000_000))"
    }
    if absVal >= 1_000_000 {
      return "\(sign)\(String(format: "%.1fM", absVal / 1_000_000))"
    }
    if absVal >= 10_000 {
      return "\(sign)\(String(format: "%.1fK", absVal / 1_000))"
    }
    return value.formatted(.number)
  }

  static func shortWindow(_ name: String) -> String {
    let lower = name.lowercased()
    if lower.contains("5h") || name.contains("5 小时") || name.contains("5小时") { return "5h" }
    if lower.contains("7d") || lower.contains("week") || name.contains("每周")
      || name.contains("7 天") || name.contains("7天")
    {
      return "7d"
    }
    if lower.contains("24h") || lower.contains("1d") || lower.contains("day")
      || name.contains("24 小时") || name.contains("24小时") || name.contains("每日")
    {
      return "24h"
    }
    if lower.contains("1h") || name.contains("1 小时") || name.contains("1小时") { return "1h" }
    let parts = name.components(separatedBy: "·")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.last ?? name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func bucketLabel(_ name: String, compact: Bool = false) -> String {
    let lower = name.lowercased()
    let win = shortWindow(name)
    if lower.contains("gemini") {
      return compact ? "Gem \(win)" : "Gemini \(win)"
    }
    if lower.contains("claude") || lower.contains("gpt") || lower.contains("anthropic") {
      return compact ? "Cld \(win)" : "Claude \(win)"
    }
    if lower.contains("opus") {
      return "Opus \(win)"
    }
    if lower.contains("sonnet") {
      return compact ? "Son \(win)" : "Sonnet \(win)"
    }
    return win
  }

  private static func windowRank(_ name: String) -> Int {
    let lower = name.lowercased()
    if lower.contains("opus") { return 5 }
    if lower.contains("sonnet") { return 6 }
    switch shortWindow(name) {
    case "1h": return 1
    case "5h": return 2
    case "24h": return 3
    case "7d": return 4
    default: return 7
    }
  }

  private static func groupRank(_ name: String) -> Int {
    let lower = name.lowercased()
    if lower.contains("gemini") { return 0 }
    if lower.contains("claude") || lower.contains("gpt") || lower.contains("anthropic") { return 1 }
    return 2
  }

  static func orderedBuckets(_ buckets: [Bucket]) -> [Bucket] {
    buckets.enumerated()
      .sorted { lhs, rhs in
        let lg = groupRank(lhs.element.name)
        let rg = groupRank(rhs.element.name)
        if lg != rg { return lg < rg }
        let lw = windowRank(lhs.element.name)
        let rw = windowRank(rhs.element.name)
        if lw != rw { return lw < rw }
        return lhs.offset < rhs.offset
      }
      .map(\.element)
  }

  /// Picks the headline bucket (surfacing the lowest depleted/low bucket first so alerts are never hidden)
  /// alongside the most informative secondary bucket.
  static func prioritizedBuckets(_ buckets: [Bucket], threshold: Double) -> (
    primary: Bucket?, secondary: Bucket?
  ) {
    let ordered = orderedBuckets(buckets)
    guard !ordered.isEmpty else { return (nil, nil) }

    let primaryIndex: Int
    if let lowestLow = ordered.enumerated()
      .filter({ $0.element.remaining <= threshold })
      .min(by: { $0.element.remaining < $1.element.remaining })
    {
      primaryIndex = lowestLow.offset
    } else {
      primaryIndex = 0
    }

    let primary = ordered[primaryIndex]
    let others = ordered.enumerated().filter { $0.offset != primaryIndex }.map(\.element)
    let secondary: Bucket?
    if let nextLow = others.filter({ $0.remaining <= threshold })
      .min(by: { $0.remaining < $1.remaining })
    {
      secondary = nextLow
    } else {
      secondary = others.first
    }
    return (primary, secondary)
  }

  static func cleanAccount(_ quota: Quota) -> String? {
    guard let raw = quota.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    return raw
  }
}

// MARK: - Palette & Shared Micro Views

private struct WidgetPalette {
  let isFullColor: Bool
  let colorScheme: ColorScheme

  var cardFill: Color {
    if !isFullColor { return Color.primary.opacity(0.08) }
    return colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.032)
  }

  var cardBorder: Color {
    if !isFullColor { return Color.primary.opacity(0.14) }
    return colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.065)
  }

  var pillFill: Color {
    if !isFullColor { return Color.primary.opacity(0.11) }
    return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
  }

  var trackFill: Color {
    if !isFullColor { return Color.primary.opacity(0.20) }
    return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.085)
  }

  var divider: Color {
    if !isFullColor { return Color.primary.opacity(0.16) }
    return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
  }

  var mutedText: Color {
    isFullColor ? Color.secondary.opacity(colorScheme == .dark ? 0.82 : 0.85) : Color.secondary
  }

  var warningColor: Color {
    if !isFullColor { return .primary }
    return colorScheme == .dark
      ? Color(red: 0.99, green: 0.74, blue: 0.24)
      : Color(red: 0.78, green: 0.43, blue: 0.02)
  }

  var criticalColor: Color {
    if !isFullColor { return .primary }
    return colorScheme == .dark
      ? Color(red: 0.98, green: 0.45, blue: 0.45)
      : Color(red: 0.80, green: 0.16, blue: 0.16)
  }

  var healthyColor: Color {
    if !isFullColor { return .primary }
    return colorScheme == .dark
      ? Color(red: 0.29, green: 0.86, blue: 0.50)
      : Color(red: 0.09, green: 0.54, blue: 0.27)
  }

  func statusColor(remaining: Double, threshold: Double) -> Color {
    if !isFullColor { return .primary }
    if remaining <= 5 { return criticalColor }
    if remaining <= threshold { return warningColor }
    return .primary
  }

  func barStyle(brand: WidgetBrand, remaining: Double, threshold: Double) -> AnyShapeStyle {
    if !isFullColor {
      return AnyShapeStyle(Color.primary)
    }
    if remaining <= 5 {
      return AnyShapeStyle(
        LinearGradient(
          colors: [Color(red: 0.86, green: 0.18, blue: 0.18), Color(red: 0.97, green: 0.44, blue: 0.44)],
          startPoint: .leading, endPoint: .trailing))
    }
    if remaining <= threshold {
      return AnyShapeStyle(
        LinearGradient(
          colors: [Color(red: 0.85, green: 0.47, blue: 0.04), Color(red: 0.98, green: 0.74, blue: 0.20)],
          startPoint: .leading, endPoint: .trailing))
    }
    return AnyShapeStyle(brand.barGradient)
  }
}

private struct WidgetCanvasBackground: View {
  let isFullColor: Bool
  let colorScheme: ColorScheme

  var body: some View {
    if isFullColor {
      LinearGradient(
        colors: colorScheme == .dark
          ? [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.075, green: 0.082, blue: 0.105)]
          : [Color(red: 0.995, green: 0.997, blue: 1.0), Color(red: 0.945, green: 0.955, blue: 0.975)],
        startPoint: .top,
        endPoint: .bottom
      )
    } else {
      Color.clear
    }
  }
}

private struct ProviderGlyph: View {
  let brand: WidgetBrand
  let symbolOverride: String?
  let size: CGFloat
  let palette: WidgetPalette

  init(
    brand: WidgetBrand,
    symbolOverride: String? = nil,
    size: CGFloat = 15,
    palette: WidgetPalette
  ) {
    self.brand = brand
    self.symbolOverride = symbolOverride
    self.size = size
    self.palette = palette
  }

  var body: some View {
    let accent = brand.accentColor(for: palette.colorScheme)
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        .fill(
          palette.isFullColor
            ? accent.opacity(palette.colorScheme == .dark ? 0.18 : 0.13)
            : Color.primary.opacity(0.11)
        )
      Image(systemName: symbolOverride ?? brand.symbolName)
        .font(.system(size: size * 0.56, weight: .semibold))
        .foregroundStyle(palette.isFullColor ? accent : .primary)
        .widgetAccentable()
    }
    .frame(width: size, height: size)
  }
}

private struct AccountTag: View {
  let text: String
  let palette: WidgetPalette

  var body: some View {
    Text(text)
      .font(.system(size: 9, weight: .medium))
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.horizontal, 5)
      .padding(.vertical, 1.5)
      .background(palette.pillFill, in: Capsule())
      .fixedSize(horizontal: false, vertical: true)
  }
}

private struct QuotaProgressTrack: View {
  let remaining: Double
  let brand: WidgetBrand
  let threshold: Double
  let height: CGFloat
  let palette: WidgetPalette

  var body: some View {
    let clamped = min(100, max(0, remaining))
    let fraction = clamped / 100.0
    GeometryReader { proxy in
      let width = proxy.size.width
      let fillWidth: CGFloat = {
        guard clamped > 0 else { return 0 }
        return max(height, width * fraction)
      }()
      ZStack(alignment: .leading) {
        Capsule()
          .fill(palette.trackFill)
        if fillWidth > 0 {
          Capsule()
            .fill(palette.barStyle(brand: brand, remaining: clamped, threshold: threshold))
            .frame(width: min(width, fillWidth))
            .widgetAccentable()
        }
      }
    }
    .frame(height: height)
  }
}

// MARK: - Main Widget View

struct UsageWidgetView: View {
  let entry: Entry
  @Environment(\.widgetFamily) var size
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: WidgetPalette {
    WidgetPalette(isFullColor: renderingMode == .fullColor, colorScheme: colorScheme)
  }

  var body: some View {
    Group {
      switch size {
      case .systemSmall:
        smallView
      case .systemLarge:
        largeView
      default:
        mediumView
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .containerBackground(for: .widget) {
      WidgetCanvasBackground(isFullColor: palette.isFullColor, colorScheme: colorScheme)
    }
    .widgetURL(URL(string: "aiusage://quota"))
  }

  // MARK: - Shared Header & Empty State

  private func widgetHeader(snapshot: Payload?, compact: Bool, overflowCount: Int = 0) -> some View {
    HStack(spacing: 5) {
      Image(systemName: "gauge.with.dots.needle.67percent")
        .font(.system(size: compact ? 11 : 12.5, weight: .semibold))
        .foregroundStyle(palette.isFullColor ? WidgetBrand.codex.accentColor(for: colorScheme) : .primary)
        .widgetAccentable()
      Text("AI Usage")
        .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
      if overflowCount > 0 {
        Text("+\(overflowCount)")
          .font(.system(size: 9, weight: .medium).monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 4.5)
          .padding(.vertical, 1)
          .background(palette.pillFill, in: Capsule())
      }
      Spacer(minLength: 4)
      if let snapshot {
        HStack(spacing: 3) {
          Image(systemName: "clock")
            .font(.system(size: compact ? 8.5 : 9.5, weight: .medium))
          Text(WidgetFormat.clock(snapshot.date))
            .font(.system(size: compact ? 10 : 10.5, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(palette.mutedText)
        .fixedSize()
      }
    }
  }

  private func emptyState(compact: Bool) -> some View {
    VStack(spacing: 6) {
      Spacer(minLength: 0)
      Image(systemName: "gauge.with.dots.needle.33percent")
        .font(.system(size: compact ? 20 : 22, weight: .medium))
        .foregroundStyle(.secondary)
      Text("暂无额度快照")
        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
        .foregroundStyle(.primary)
      Text("打开主应用同步最新数据")
        .font(.system(size: compact ? 9.5 : 10.5))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Small Layout

  private var smallView: some View {
    let snapshot = entry.snapshot
    let threshold = snapshot?.threshold ?? 15

    return VStack(alignment: .leading, spacing: 0) {
      if let snapshot, let quota = snapshot.quotas.first {
        let brand = WidgetBrand.from(quota)
        let hasBalanceDetail =
          quota.buckets.isEmpty
          && !quota.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let balance = hasBalanceDetail ? BalanceSummary.parse(quota.detail) : nil
        let account = WidgetFormat.cleanAccount(quota)

        // Header: Provider identity + update clock
        HStack(spacing: 4) {
          if account == nil {
            ProviderGlyph(
              brand: brand,
              symbolOverride: balance?.symbolName,
              size: 15,
              palette: palette
            )
          }
          Text(quota.title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .layoutPriority(1)
          if let account {
            AccountTag(text: account, palette: palette)
          }
          Spacer(minLength: 2)
          Text(WidgetFormat.clock(quota.time))
            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
            .foregroundStyle(quota.isStale ? palette.warningColor : palette.mutedText)
            .fixedSize()
        }

        if let balance {
          smallBalanceBody(balance: balance, quota: quota, brand: brand)
        } else {
          smallBucketsBody(
            quota: quota,
            brand: brand,
            threshold: threshold,
            referenceDate: snapshot.date
          )
        }
      } else {
        widgetHeader(snapshot: nil, compact: true)
        emptyState(compact: true)
      }
    }
    .padding(12)
  }

  private func smallBucketsBody(
    quota: Quota,
    brand: WidgetBrand,
    threshold: Double,
    referenceDate: Date
  ) -> some View {
    let picked = WidgetFormat.prioritizedBuckets(quota.buckets, threshold: threshold)
    let displayBuckets = [picked.primary, picked.secondary].compactMap { $0 }

    return VStack(alignment: .leading, spacing: 0) {
      if let primary = picked.primary {
        let pct = WidgetFormat.clampedPercent(primary.remaining)
        let isLow = primary.remaining <= threshold
        let valueColor = palette.statusColor(remaining: primary.remaining, threshold: threshold)

        Spacer(minLength: 4)

        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Text("\(pct)%")
            .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(valueColor)
            .widgetAccentable(isLow)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2.5) {
              if isLow {
                Image(systemName: "exclamationmark.circle.fill")
                  .font(.system(size: 8.5, weight: .semibold))
                  .foregroundStyle(valueColor)
                  .widgetAccentable()
              }
              Text(WidgetFormat.bucketLabel(primary.name, compact: true))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isLow ? valueColor : .secondary)
                .lineLimit(1)
            }
            Text("剩余额度")
              .font(.system(size: 9))
              .foregroundStyle(palette.mutedText)
              .lineLimit(1)
          }
          Spacer(minLength: 0)
        }

        Spacer(minLength: 6)

        VStack(alignment: .leading, spacing: 6) {
          ForEach(Array(displayBuckets.enumerated()), id: \.offset) { _, bucket in
            let bPct = WidgetFormat.clampedPercent(bucket.remaining)
            let bLow = bucket.remaining <= threshold
            let bLabel = WidgetFormat.bucketLabel(bucket.name, compact: true)
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 4) {
                Text(bLabel)
                  .font(.system(size: 9.5, weight: .medium))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(bPct)%")
                  .font(.system(size: 10, weight: .semibold).monospacedDigit())
                  .foregroundStyle(
                    bLow
                      ? palette.statusColor(remaining: bucket.remaining, threshold: threshold)
                      : .primary
                  )
              }
              QuotaProgressTrack(
                remaining: bucket.remaining,
                brand: brand,
                threshold: threshold,
                height: 4.5,
                palette: palette
              )
            }
          }
          if displayBuckets.count == 1,
            let reset = WidgetFormat.resetLabel(primary.reset, relativeTo: referenceDate)
          {
            Text(reset)
              .font(.system(size: 9, weight: .medium).monospacedDigit())
              .foregroundStyle(palette.mutedText)
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(palette.cardFill)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(palette.cardBorder, lineWidth: 0.5)
        )
      } else {
        Spacer(minLength: 0)
        Text("暂无可用额度")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
    }
  }

  private func smallBalanceBody(
    balance: BalanceSummary,
    quota: Quota,
    brand: WidgetBrand
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Spacer(minLength: 6)

      Text(balance.primaryAmount)
        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
        .foregroundStyle(balance.isAvailable ? .primary : palette.warningColor)
        .widgetAccentable(!balance.isAvailable)
        .lineLimit(1)
        .minimumScaleFactor(0.65)

      HStack(spacing: 4) {
        Circle()
          .fill(balance.isAvailable ? palette.healthyColor : palette.warningColor)
          .frame(width: 5.5, height: 5.5)
          .widgetAccentable()
        Text(balance.isAvailable ? "余额可用" : "余额不足")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(.secondary)
      }
      .padding(.top, 2)

      Spacer(minLength: 8)

      VStack(alignment: .leading, spacing: 4) {
        if let breakdown = balance.breakdown {
          Text(breakdown)
            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        if !balance.secondaryAmounts.isEmpty {
          Text(balance.secondaryAmounts.joined(separator: " · "))
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
        }
        if balance.breakdown == nil && balance.secondaryAmounts.isEmpty {
          Text(quota.detail.isEmpty ? "账户余额" : quota.detail)
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(palette.cardFill)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(palette.cardBorder, lineWidth: 0.5)
      )
    }
  }

  // MARK: - Medium Layout

  private var mediumView: some View {
    let snapshot = entry.snapshot
    let threshold = snapshot?.threshold ?? 15
    let visible = Array((snapshot?.quotas ?? []).prefix(3))
    let overflow = max(0, (snapshot?.quotas.count ?? 0) - visible.count)

    return VStack(alignment: .leading, spacing: 7) {
      widgetHeader(snapshot: snapshot, compact: true, overflowCount: overflow)

      if !visible.isEmpty {
        VStack(spacing: 5.5) {
          ForEach(visible) { quota in
            mediumQuotaRow(
              quota: quota,
              threshold: threshold,
              fillHeight: visible.count >= 3
            )
          }
        }
        if visible.count < 3 {
          Spacer(minLength: 0)
        }
      } else {
        emptyState(compact: true)
      }
    }
    .padding(.horizontal, 13)
    .padding(.vertical, 11)
  }

  private func mediumQuotaRow(quota: Quota, threshold: Double, fillHeight: Bool) -> some View {
    let brand = WidgetBrand.from(quota)
    let account = WidgetFormat.cleanAccount(quota)
    let hasBalanceDetail =
      quota.buckets.isEmpty
      && !quota.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let balance = hasBalanceDetail ? BalanceSummary.parse(quota.detail) : nil

    return VStack(alignment: .leading, spacing: 4) {
      if let balance {
        HStack(spacing: 6) {
          ProviderGlyph(
            brand: brand,
            symbolOverride: balance.symbolName,
            size: 15,
            palette: palette
          )
          Text(quota.title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .layoutPriority(1)
          if let account {
            AccountTag(text: account, palette: palette)
          }
          Spacer(minLength: 4)
          HStack(spacing: 3.5) {
            Circle()
              .fill(balance.isAvailable ? palette.healthyColor : palette.warningColor)
              .frame(width: 5, height: 5)
              .widgetAccentable()
            Text(balance.isAvailable ? "可用" : "不足")
              .font(.system(size: 9.5, weight: .medium))
              .foregroundStyle(.secondary)
          }
          Text(balance.primaryAmount)
            .font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(balance.isAvailable ? .primary : palette.warningColor)
            .widgetAccentable(!balance.isAvailable)
            .fixedSize()
        }

        HStack(spacing: 6) {
          Text(balance.breakdown ?? (quota.detail.isEmpty ? "账户余额" : quota.detail))
            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)
          Spacer(minLength: 4)
          if !balance.secondaryAmounts.isEmpty {
            Text(balance.secondaryAmounts.joined(separator: " · "))
              .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
              .foregroundStyle(.secondary)
              .fixedSize()
          }
        }
      } else {
        let picked = WidgetFormat.prioritizedBuckets(quota.buckets, threshold: threshold)
        HStack(spacing: 5) {
          ProviderGlyph(brand: brand, size: 15, palette: palette)
          Text(quota.title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .layoutPriority(1)
          if let account {
            AccountTag(text: account, palette: palette)
          }
          Spacer(minLength: 4)
          if let secondary = picked.secondary {
            let sPct = WidgetFormat.clampedPercent(secondary.remaining)
            let sLabel = WidgetFormat.bucketLabel(secondary.name, compact: true)
            Text("\(sLabel) \(sPct)%")
              .font(.system(size: 9.5, weight: .medium).monospacedDigit())
              .foregroundStyle(palette.mutedText)
              .lineLimit(1)
            Text("·")
              .font(.system(size: 9.5))
              .foregroundStyle(palette.mutedText)
          }
          if let primary = picked.primary {
            let pct = WidgetFormat.clampedPercent(primary.remaining)
            let isLow = primary.remaining <= threshold
            let statusColor = palette.statusColor(remaining: primary.remaining, threshold: threshold)
            HStack(spacing: 3) {
              Text(WidgetFormat.bucketLabel(primary.name, compact: true))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
              if isLow {
                Image(systemName: "exclamationmark.circle.fill")
                  .font(.system(size: 8.5, weight: .semibold))
                  .foregroundStyle(statusColor)
                  .widgetAccentable()
              }
              Text("\(pct)%")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(statusColor)
                .widgetAccentable(isLow)
            }
            .fixedSize()
          } else {
            Text("暂无数据")
              .font(.system(size: 10))
              .foregroundStyle(.secondary)
          }
        }

        if let primary = picked.primary {
          QuotaProgressTrack(
            remaining: primary.remaining,
            brand: brand,
            threshold: threshold,
            height: 4.5,
            palette: palette
          )
        }
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : 44, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 8.5, style: .continuous)
        .fill(palette.cardFill)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8.5, style: .continuous)
        .strokeBorder(palette.cardBorder, lineWidth: 0.5)
    )
  }

  // MARK: - Large Layout

  private var largeView: some View {
    let snapshot = entry.snapshot
    let threshold = snapshot?.threshold ?? 15
    let visible = Array((snapshot?.quotas ?? []).prefix(6))
    let overflow = max(0, (snapshot?.quotas.count ?? 0) - visible.count)
    let isDense = visible.count >= 6

    return VStack(alignment: .leading, spacing: isDense ? 5.5 : 8) {
      widgetHeader(snapshot: snapshot, compact: isDense, overflowCount: overflow)

      if let snapshot, !visible.isEmpty {
        VStack(spacing: isDense ? 4 : 6) {
          ForEach(visible) { quota in
            largeQuotaCard(
              quota: quota,
              threshold: threshold,
              referenceDate: snapshot.date,
              fillHeight: visible.count >= 5,
              compact: isDense
            )
          }
        }

        if visible.count < 5 {
          Spacer(minLength: 4)
        }

        largeFooter(snapshot: snapshot, compact: isDense)
      } else {
        emptyState(compact: false)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, isDense ? 9 : 12)
  }

  private func largeQuotaCard(
    quota: Quota,
    threshold: Double,
    referenceDate: Date,
    fillHeight: Bool,
    compact: Bool = false
  ) -> some View {
    let brand = WidgetBrand.from(quota)
    let account = WidgetFormat.cleanAccount(quota)
    let hasBalanceDetail =
      quota.buckets.isEmpty
      && !quota.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let balance = hasBalanceDetail ? BalanceSummary.parse(quota.detail) : nil
    let glyphSize: CGFloat = compact ? 14 : 16
    let titleSize: CGFloat = compact ? 11.5 : 12
    let metaSize: CGFloat = compact ? 9 : 9.5

    return VStack(alignment: .leading, spacing: compact ? 2.5 : 4) {
      if let balance {
        HStack(spacing: compact ? 5 : 6) {
          ProviderGlyph(
            brand: brand,
            symbolOverride: balance.symbolName,
            size: glyphSize,
            palette: palette
          )
          Text(quota.title)
            .font(.system(size: titleSize, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .layoutPriority(1)
          if let account {
            AccountTag(text: account, palette: palette)
          }
          Spacer(minLength: 4)
          HStack(spacing: 3.5) {
            Circle()
              .fill(balance.isAvailable ? palette.healthyColor : palette.warningColor)
              .frame(width: 5, height: 5)
              .widgetAccentable()
            Text(balance.isAvailable ? "可用" : "余额不足")
              .font(.system(size: metaSize, weight: .medium))
              .foregroundStyle(.secondary)
          }
          Text(balance.primaryAmount)
            .font(.system(size: compact ? 12 : 13, weight: .bold).monospacedDigit())
            .foregroundStyle(balance.isAvailable ? .primary : palette.warningColor)
            .widgetAccentable(!balance.isAvailable)
            .fixedSize()
        }

        HStack(spacing: 6) {
          let detailParts: [String] = {
            var list: [String] = []
            if let b = balance.breakdown { list.append(b) }
            if !balance.secondaryAmounts.isEmpty {
              list.append(balance.secondaryAmounts.joined(separator: " · "))
            }
            if list.isEmpty && !quota.detail.isEmpty { list.append(quota.detail) }
            return list
          }()
          Text(detailParts.isEmpty ? "账户余额" : detailParts.joined(separator: " · "))
            .font(.system(size: metaSize, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text(WidgetFormat.clock(quota.time))
            .font(.system(size: metaSize, weight: .medium).monospacedDigit())
            .foregroundStyle(quota.isStale ? palette.warningColor : palette.mutedText)
            .fixedSize()
        }
      } else {
        let picked = WidgetFormat.prioritizedBuckets(quota.buckets, threshold: threshold)

        HStack(spacing: compact ? 5 : 6) {
          ProviderGlyph(brand: brand, size: glyphSize, palette: palette)
          Text(quota.title)
            .font(.system(size: titleSize, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .layoutPriority(1)
          if let account {
            AccountTag(text: account, palette: palette)
          }
          Spacer(minLength: 4)
          if let primary = picked.primary {
            let pct = WidgetFormat.clampedPercent(primary.remaining)
            let isLow = primary.remaining <= threshold
            let statusColor = palette.statusColor(remaining: primary.remaining, threshold: threshold)
            HStack(spacing: 3.5) {
              Text(WidgetFormat.bucketLabel(primary.name, compact: compact))
                .font(.system(size: metaSize, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
              if isLow {
                Image(systemName: "exclamationmark.circle.fill")
                  .font(.system(size: compact ? 8.5 : 9, weight: .semibold))
                  .foregroundStyle(statusColor)
                  .widgetAccentable()
              }
              Text("\(pct)%")
                .font(.system(size: compact ? 11.5 : 12.5, weight: .bold).monospacedDigit())
                .foregroundStyle(statusColor)
                .widgetAccentable(isLow)
            }
            .fixedSize()
          } else {
            Text("暂无数据")
              .font(.system(size: compact ? 9.5 : 10))
              .foregroundStyle(.secondary)
          }
        }

        if let primary = picked.primary {
          QuotaProgressTrack(
            remaining: primary.remaining,
            brand: brand,
            threshold: threshold,
            height: compact ? 3.5 : 4.5,
            palette: palette
          )

          HStack(spacing: 6) {
            if let secondary = picked.secondary {
              let sPct = WidgetFormat.clampedPercent(secondary.remaining)
              let sLabel = WidgetFormat.bucketLabel(secondary.name, compact: compact)
              Text("\(sLabel) \(sPct)%")
                .font(.system(size: metaSize, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.mutedText)
                .lineLimit(1)
            }
            if let reset = WidgetFormat.resetLabel(primary.reset, relativeTo: referenceDate) {
              if picked.secondary != nil {
                Text("·")
                  .font(.system(size: metaSize))
                  .foregroundStyle(palette.mutedText)
              }
              Text(reset)
                .font(.system(size: metaSize, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.mutedText)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2.5) {
              if quota.isStale {
                Image(systemName: "clock.badge.exclamationmark")
                  .font(.system(size: compact ? 8 : 8.5, weight: .medium))
              }
              Text(WidgetFormat.clock(quota.time))
                .font(.system(size: metaSize, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(quota.isStale ? palette.warningColor : palette.mutedText)
            .fixedSize()
          }
        } else {
          HStack {
            Text("等待主应用刷新")
              .font(.system(size: metaSize))
              .foregroundStyle(palette.mutedText)
            Spacer()
            Text(WidgetFormat.clock(quota.time))
              .font(.system(size: metaSize, weight: .medium).monospacedDigit())
              .foregroundStyle(palette.mutedText)
          }
        }
      }
    }
    .padding(.horizontal, compact ? 9 : 10)
    .padding(.vertical, compact ? 3.5 : 5.5)
    .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : 56, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
        .fill(palette.cardFill)
    )
    .overlay(
      RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
        .strokeBorder(palette.cardBorder, lineWidth: 0.5)
    )
  }

  private func largeFooter(snapshot: Payload, compact: Bool = false) -> some View {
    let scopeLabel = Calendar.current.isDateInToday(snapshot.date) ? "今日统计" : "上次统计"
    return VStack(spacing: compact ? 4 : 6) {
      Rectangle()
        .fill(palette.divider)
        .frame(height: 0.5)

      HStack(spacing: 6) {
        Text(scopeLabel)
          .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
          .foregroundStyle(.secondary)

        Spacer(minLength: 4)

        HStack(spacing: 3) {
          Text(snapshot.count.formatted(.number))
            .font(.system(size: compact ? 10 : 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
          Text("条")
            .font(.system(size: compact ? 9 : 9.5))
            .foregroundStyle(palette.mutedText)
        }

        Text("·")
          .font(.system(size: compact ? 9.5 : 10))
          .foregroundStyle(palette.mutedText)

        HStack(spacing: 3) {
          Text(WidgetFormat.compactTokens(snapshot.input))
            .font(.system(size: compact ? 10 : 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
          Text("输入")
            .font(.system(size: compact ? 9 : 9.5))
            .foregroundStyle(palette.mutedText)
        }
      }
    }
  }
}

@main struct UsageWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "local.aiusage.quota", provider: Provider()) { entry in
      UsageWidgetView(entry: entry)
    }
    .configurationDisplayName("AI Usage")
    .description("查看本机最近一次额度快照。")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .contentMarginsDisabled()
  }
}
