import AppKit
import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - 4K / macOS HIG Adaptive UI Scale System

private struct UIScaleFactorKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
  var uiScaleFactor: CGFloat {
    get { self[UIScaleFactorKey.self] }
    set { self[UIScaleFactorKey.self] = newValue }
  }
}

/// Scales a base macOS HIG point size by the user's UI scale factor (1.0 standard / 1.15 comfortable 4K),
/// snapping to half-point increments for crisp Retina / 4K rendering.
func scaled(_ base: CGFloat, factor: CGFloat) -> CGFloat {
  (base * factor * 2.0).rounded() / 2.0
}

/// Interactive hover & full-area hit-target modifier for `.buttonStyle(.plain)` controls.
/// Ensures transparent pixels inside padded pill/button shapes reliably receive mouse clicks on macOS.
struct PlainHitTargetModifier: ViewModifier {
  var cornerRadius: CGFloat = 7
  var hoverFill: Color = AppTheme.segmentTrack
  var hoverBorder: Color = AppTheme.borderStrong
  var showHoverEffect: Bool = true
  @State private var isHovered = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    content
      .background(
        showHoverEffect && isHovered ? hoverFill : Color.clear,
        in: shape
      )
      .overlay(
        shape.strokeBorder(
          showHoverEffect && isHovered ? hoverBorder : Color.clear,
          lineWidth: 0.75
        )
      )
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }
}

extension View {
  func plainHitTarget(
    cornerRadius: CGFloat = 7,
    hoverFill: Color = AppTheme.segmentTrack,
    hoverBorder: Color = AppTheme.borderStrong,
    showHoverEffect: Bool = true
  ) -> some View {
    modifier(
      PlainHitTargetModifier(
        cornerRadius: cornerRadius,
        hoverFill: hoverFill,
        hoverBorder: hoverBorder,
        showHoverEffect: showHoverEffect
      )
    )
  }
}

func fallbackLEDState(enabled: Bool, text: String, active: Bool = false) -> StatusLED.State {
  guard enabled else { return .inactive }
  let lower = text.lowercased()
  if lower.contains("失败") || lower.contains("异常") || lower.contains("错误") || lower.contains("denied") {
    return .error
  }
  if active || lower.contains("已就绪") || lower.contains("已连接") || lower.contains("已启用")
    || lower.contains("生效") || lower.contains("降级中") || lower.contains("正常") || lower.contains("可用")
  {
    return .ok
  }
  if lower.contains("未启用") || lower.contains("关闭") {
    return .inactive
  }
  return .warn
}

// MARK: - Appearance & Adaptive Theme Tokens

enum AppTheme {
  static func colorScheme(for appearance: String) -> ColorScheme? {
    switch appearance {
    case "dark": return .dark
    case "light": return .light
    default: return nil
    }
  }

  static func adaptive(light: NSColor, dark: NSColor) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      })
  }

  private static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
  }

  // Surfaces
  static let windowBackground = adaptive(light: hex(0xF5F6F8), dark: hex(0x15171C))
  static let sidebarBackground = adaptive(light: hex(0xEBEDF2), dark: hex(0x1B1E25))
  static let railBackground = adaptive(light: hex(0xF0F2F6), dark: hex(0x181B21))
  static let toolbarBackground = adaptive(light: hex(0xF3F4F7), dark: hex(0x1B1E25))
  static let popoverBackground = adaptive(light: hex(0xF8F9FC), dark: hex(0x1C1F26))
  static let surface = adaptive(light: hex(0xFFFFFF), dark: hex(0x1F232B))
  static let surfaceSecondary = adaptive(light: hex(0xF3F5F8), dark: hex(0x252A34))
  static let segmentTrack = adaptive(light: hex(0x0F172A, alpha: 0.065), dark: hex(0xFFFFFF, alpha: 0.065))
  static let segmentActive = adaptive(light: hex(0xFFFFFF), dark: hex(0x343A47))
  static let progressTrack = adaptive(light: hex(0x0F172A, alpha: 0.09), dark: hex(0xFFFFFF, alpha: 0.10))

  // Borders
  static let border = adaptive(light: hex(0x0F172A, alpha: 0.10), dark: hex(0xFFFFFF, alpha: 0.095))
  static let borderStrong = adaptive(light: hex(0x0F172A, alpha: 0.16), dark: hex(0xFFFFFF, alpha: 0.16))
  static let borderSoft = adaptive(light: hex(0x0F172A, alpha: 0.06), dark: hex(0xFFFFFF, alpha: 0.06))

  // Text
  static let textPrimary = adaptive(light: hex(0x111827), dark: hex(0xF1F3F7))
  static let textSecondary = adaptive(light: hex(0x4B5563), dark: hex(0x9BA3B4))
  static let textTertiary = adaptive(light: hex(0x6B7280), dark: hex(0x747C8E))

  // Semantic Accents
  static let accent = adaptive(light: hex(0x2563EB), dark: hex(0x3B82F6))
  static let accentSoft = adaptive(light: hex(0x2563EB, alpha: 0.12), dark: hex(0x3B82F6, alpha: 0.18))

  static let green = adaptive(light: hex(0x16A34A), dark: hex(0x22C55E))
  static let greenText = adaptive(light: hex(0x15803D), dark: hex(0x4ADE80))
  static let greenSoft = adaptive(light: hex(0x16A34A, alpha: 0.12), dark: hex(0x22C55E, alpha: 0.15))

  static let teal = adaptive(light: hex(0x0D9488), dark: hex(0x14B8A6))
  static let tealText = adaptive(light: hex(0x0F766E), dark: hex(0x2DD4BF))
  static let tealSoft = adaptive(light: hex(0x0D9488, alpha: 0.12), dark: hex(0x14B8A6, alpha: 0.15))

  static let indigo = adaptive(light: hex(0x4F46E5), dark: hex(0x6366F1))
  static let indigoText = adaptive(light: hex(0x4338CA), dark: hex(0xA5B4FC))
  static let indigoSoft = adaptive(light: hex(0x4F46E5, alpha: 0.12), dark: hex(0x6366F1, alpha: 0.18))

  static let blueText = adaptive(light: hex(0x1D4ED8), dark: hex(0x60A5FA))
  static let blueSoft = adaptive(light: hex(0x2563EB, alpha: 0.11), dark: hex(0x3B82F6, alpha: 0.16))

  static let purpleText = adaptive(light: hex(0x6D28D9), dark: hex(0xC4B5FD))

  static let amber = adaptive(light: hex(0xD97706), dark: hex(0xF59E0B))
  static let amberText = adaptive(light: hex(0xB45309), dark: hex(0xFBBF24))
  static let amberSoft = adaptive(light: hex(0xD97706, alpha: 0.13), dark: hex(0xF59E0B, alpha: 0.16))

  static let red = adaptive(light: hex(0xDC2626), dark: hex(0xEF4444))
  static let redText = adaptive(light: hex(0xB91C1C), dark: hex(0xF87171))
  static let redSoft = adaptive(light: hex(0xDC2626, alpha: 0.12), dark: hex(0xEF4444, alpha: 0.16))

  static let coral = adaptive(light: hex(0xD97757), dark: hex(0xE88D6D))
  static let coralText = adaptive(light: hex(0xB85535), dark: hex(0xF3A68A))
  static let coralSoft = adaptive(light: hex(0xD97757, alpha: 0.13), dark: hex(0xE88D6D, alpha: 0.17))

  static let trustBorder = adaptive(light: hex(0x10B981, alpha: 0.34), dark: hex(0x34D399, alpha: 0.30))
  static let trustGradient = LinearGradient(
    colors: [
      adaptive(light: hex(0x10B981, alpha: 0.12), dark: hex(0x10B981, alpha: 0.14)),
      adaptive(light: hex(0x14B8A6, alpha: 0.05), dark: hex(0x14B8A6, alpha: 0.06)),
      adaptive(light: hex(0x2563EB, alpha: 0.06), dark: hex(0x3B82F6, alpha: 0.07)),
    ],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
  )
}

// MARK: - Provider Brand Mapping

enum ProviderBrand: String, CaseIterable, Identifiable, Sendable {
  case codex
  case claude
  case agy
  case gemini
  case deepseek
  case other

  var id: String { rawValue }

  static func from(_ raw: String) -> ProviderBrand {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if lower == "codex" || lower.hasPrefix("codex-") || lower.contains("openai") {
      return .codex
    }
    if lower == "agy" || lower.hasPrefix("agy-") || lower.hasPrefix("manager-")
      || lower.contains("antigravity") || lower.contains("反重力")
    {
      return .agy
    }
    if lower == "claude" || lower.hasPrefix("claude-") || lower.contains("claude code")
      || lower.contains("anthropic")
    {
      return .claude
    }
    if lower == "web" || lower.hasPrefix("web-") || lower.hasPrefix("cache-")
      || lower.contains("gemini")
    {
      return .gemini
    }
    if lower == "deepseek" || lower.hasPrefix("deepseek-") {
      return .deepseek
    }
    return .other
  }

  var displayName: String {
    switch self {
    case .codex: "Codex"
    case .claude: "Claude Code"
    case .agy: "Antigravity"
    case .gemini: "Gemini 网页"
    case .deepseek: "DeepSeek"
    case .other: "其他"
    }
  }

  var shortName: String {
    switch self {
    case .codex: "Codex"
    case .claude: "Claude"
    case .agy: "AGY"
    case .gemini: "Gemini"
    case .deepseek: "DeepSeek"
    case .other: "其他"
    }
  }

  var accentColor: Color {
    switch self {
    case .codex: AppTheme.teal
    case .claude: AppTheme.coral
    case .agy: AppTheme.indigo
    case .gemini: AppTheme.accent
    case .deepseek: AppTheme.blueText
    case .other: AppTheme.textSecondary
    }
  }

  var textColor: Color {
    switch self {
    case .codex: AppTheme.tealText
    case .claude: AppTheme.coralText
    case .agy: AppTheme.indigoText
    case .gemini: AppTheme.blueText
    case .deepseek: AppTheme.blueText
    case .other: AppTheme.textSecondary
    }
  }

  var softColor: Color {
    switch self {
    case .codex: AppTheme.tealSoft
    case .claude: AppTheme.coralSoft
    case .agy: AppTheme.indigoSoft
    case .gemini: AppTheme.blueSoft
    case .deepseek: AppTheme.blueSoft
    case .other: AppTheme.segmentTrack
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
    case .agy:
      LinearGradient(
        colors: [Color(red: 0.39, green: 0.40, blue: 0.95), Color(red: 0.55, green: 0.36, blue: 0.96)],
        startPoint: .leading, endPoint: .trailing)
    case .gemini:
      LinearGradient(
        colors: [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.22, green: 0.74, blue: 0.97)],
        startPoint: .leading, endPoint: .trailing)
    case .deepseek:
      LinearGradient(
        colors: [Color(red: 0.15, green: 0.39, blue: 0.92), Color(red: 0.22, green: 0.74, blue: 0.97)],
        startPoint: .leading, endPoint: .trailing)
    case .other:
      LinearGradient(colors: [.secondary, .secondary.opacity(0.7)], startPoint: .leading, endPoint: .trailing)
    }
  }
}

// MARK: - Formatting Helpers

func compact(_ n: Int) -> String {
  let absVal = Double(abs(n))
  let sign = n < 0 ? "-" : ""
  if absVal >= 1_000_000_000 {
    return String(format: "%@%.2fB", sign, absVal / 1_000_000_000)
  }
  if absVal >= 1_000_000 {
    return String(format: "%@%.2fM", sign, absVal / 1_000_000)
  }
  if absVal >= 10_000 {
    return String(format: "%@%.1fK", sign, absVal / 1_000)
  }
  if absVal >= 1_000 {
    return String(format: "%@%.2fK", sign, absVal / 1_000)
  }
  return "\(n)"
}

func percent(_ ratio: Double?) -> String {
  guard let ratio else { return "—" }
  return String(format: "%.1f%%", ratio * 100)
}

func formatDuration(_ ms: Double?) -> String {
  guard let ms, ms >= 0 else { return "—" }
  if ms < 1000 {
    return "\(Int(ms.rounded()))ms"
  }
  if ms < 10_000 {
    return String(format: "%.2fs", ms / 1000.0)
  }
  return String(format: "%.1fs", ms / 1000.0)
}

func formatTPS(_ tps: Double?) -> String {
  guard let tps, tps.isFinite, tps > 0 else { return "—" }
  return String(format: "%.1f", tps)
}

func formatCosts(_ costs: [String: Double]) -> String {
  guard !costs.isEmpty else { return "—" }
  return costs.keys.sorted().map { currency in
    let value = costs[currency] ?? 0
    let symbol: String
    switch currency.uppercased() {
    case "USD": symbol = "$"
    case "CNY", "RMB": symbol = "¥"
    default: symbol = currency + " "
    }
    if value < 0.01 && value > 0 {
      return symbol + String(format: "%.4f", value)
    }
    return symbol + String(format: "%.2f", value)
  }.joined(separator: " · ")
}

func formatDisplayCosts(
  _ costs: [String: Double], currency: DisplayCurrency, rate: Double
) -> String {
  CurrencyConverter.format(costs, display: currency, usdToCny: rate)
}

func title(_ id: String) -> String {
  switch id {
  case "codex": return "Codex"
  case "claude": return "Claude Code"
  case "agy": return "Antigravity"
  case "deepseek": return "DeepSeek"
  case "web": return "Gemini 网页"
  default:
    if id.hasPrefix("claude-") {
      return "Claude Code"
    }
    if id.hasPrefix("web-") {
      return "Gemini 网页 · 槽位 " + id.dropFirst(4)
    }
    if id.hasPrefix("cache-") {
      return "Gemini 网页快照"
    }
    if id.hasPrefix("manager-") || id.hasPrefix("agy-") {
      return "Antigravity"
    }
    return id
  }
}

func countdown(_ date: Date?, now: Date) -> String {
  guard let date else { return "—" }
  let secs = date.timeIntervalSince(now)
  if secs <= 0 { return "即将重置" }
  let mins = Int(ceil(secs / 60))
  if mins >= 1440 {
    let days = mins / 1440
    let hours = (mins % 1440) / 60
    return "\(days)d \(hours)h"
  }
  let hours = mins / 60
  let remMins = mins % 60
  if hours > 0 {
    return "\(hours)h \(remMins)m"
  }
  return "\(remMins)m"
}

func compactCountdown(_ date: Date?, now: Date) -> String {
  guard let date else { return "—" }
  let secs = date.timeIntervalSince(now)
  if secs <= 0 { return "0m" }
  let mins = Int(ceil(secs / 60))
  if mins >= 1440 {
    let days = mins / 1440
    let hours = (mins % 1440) / 60
    return "\(days)d\(hours)h"
  }
  let hours = mins / 60
  let remMins = mins % 60
  if hours > 0 {
    return "\(hours)h\(remMins)m"
  }
  return "\(remMins)m"
}

func windowCycleDuration(for bucketName: String) -> TimeInterval? {
  let lower = bucketName.lowercased()
  if lower.contains("5h") || bucketName.contains("5 小时") || bucketName.contains("5小时") {
    return 5 * 3600
  }
  if lower.contains("7d") || lower.contains("week") || bucketName.contains("每周")
    || bucketName.contains("7 天") || bucketName.contains("7天")
  {
    return 7 * 86400
  }
  if lower.contains("24h") || lower.contains("1d") || lower.contains("day")
    || bucketName.contains("24 小时") || bucketName.contains("24小时") || bucketName.contains("每日")
  {
    return 24 * 3600
  }
  if lower.contains("1h") || bucketName.contains("1 小时") || bucketName.contains("1小时") {
    return 3600
  }
  return nil
}

/// Normalizes Chinese/English quota window names (e.g. "Gemini · 5 小时", "Claude / GPT · 每周")
/// into clean compact labels ("5h", "7d", "24h", "1h").
func shortWindowLabel(_ name: String) -> String {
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
  let parts = name.components(separatedBy: "·").map {
    $0.trimmingCharacters(in: .whitespacesAndNewlines)
  }.filter { !$0.isEmpty }
  if parts.count >= 2, let last = parts.last {
    return last
  }
  return name.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Clean display label for Claude Code quota buckets ("5h", "7d", "Opus 7d", "Sonnet 7d").
func claudeBucketDisplayLabel(_ name: String, verbose: Bool = false) -> String {
  let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
  let lower = trimmed.lowercased()
  let win = shortWindowLabel(trimmed)
  if lower.contains("opus") { return "Opus \(win)" }
  if lower.contains("sonnet") { return "Sonnet \(win)" }
  if verbose {
    if win == "5h" { return "5h 窗口" }
    if win == "7d" { return "7d 周额度" }
    return "\(win) 窗口"
  }
  return win
}

/// Clean popover single-line label for Antigravity buckets ("Gemini 5h", "Gemini 7d", "Claude 5h", "Claude 7d").
func agyBucketDisplayLabel(_ name: String) -> String {
  let lower = name.lowercased()
  let window = shortWindowLabel(name)
  if lower.contains("gemini") { return "Gemini \(window)" }
  if lower.contains("claude") || lower.contains("gpt") || lower.contains("anthropic") {
    return "Claude \(window)"
  }
  return window
}

/// Stable-sorts quota buckets by window duration ascending so 5h always appears before 7d.
func orderedBuckets(_ buckets: [Bucket]) -> [Bucket] {
  buckets.enumerated()
    .sorted { lhs, rhs in
      let ld = windowCycleDuration(for: lhs.element.name) ?? .greatestFiniteMagnitude
      let rd = windowCycleDuration(for: rhs.element.name) ?? .greatestFiniteMagnitude
      if ld != rd { return ld < rd }
      return lhs.offset < rhs.offset
    }
    .map(\.element)
}

/// Splits Antigravity buckets into Gemini / Claude / Other groups, each ordered shortest window first (5h before 7d).
func splitAgyBuckets(_ buckets: [Bucket]) -> (gemini: [Bucket], claude: [Bucket], other: [Bucket]) {
  var gemini: [Bucket] = []
  var claude: [Bucket] = []
  var other: [Bucket] = []
  for b in buckets {
    let lower = b.name.lowercased()
    if lower.contains("gemini") {
      gemini.append(b)
    } else if lower.contains("claude") || lower.contains("gpt") || lower.contains("anthropic") {
      claude.append(b)
    } else {
      other.append(b)
    }
  }
  return (orderedBuckets(gemini), orderedBuckets(claude), orderedBuckets(other))
}

/// Returns Antigravity buckets in canonical display order: Gemini 5h/7d, then Claude 5h/7d, then Other.
func orderedAgyBuckets(_ buckets: [Bucket]) -> [Bucket] {
  let split = splitAgyBuckets(buckets)
  return split.gemini + split.claude + split.other
}

/// Computes elapsed time ratio in [0, 1] for a quota window based on its reset timestamp and cycle period.
func elapsedTimeRatio(for bucket: Bucket, now: Date) -> Double? {
  guard let reset = bucket.reset, let period = windowCycleDuration(for: bucket.name), period > 0 else {
    return nil
  }
  let remaining = reset.timeIntervalSince(now)
  if remaining < 0 || remaining > period * 1.05 { return nil }
  let elapsed = period - remaining
  return min(0.98, max(0.02, elapsed / period))
}

func burnRateText(_ bucket: Bucket, now: Date) -> String? {
  guard let rate = bucket.burnRatePerHour, rate >= 0.1 else { return nil }
  let rateText = rate >= 10 ? "~\(Int(rate.rounded()))%/h" : String(format: "~%.1f%%/h", rate)
  if let eta = bucket.estimatedDepletion {
    let secs = eta.timeIntervalSince(now)
    if secs <= 0 {
      return "\(rateText) · 即将耗尽"
    }
    let mins = Int(ceil(secs / 60))
    let etaText: String
    if mins >= 1440 {
      etaText = "\(mins / 1440)d \((mins % 1440) / 60)h"
    } else if mins >= 60 {
      etaText = "\(mins / 60)h \(mins % 60)m"
    } else {
      etaText = "\(mins)m"
    }
    return "\(rateText) · 预计 \(etaText) 耗尽"
  }
  return rateText
}

// MARK: - DeepSeek Detail Parser

struct DeepSeekBalanceInfo: Sendable {
  let isAvailable: Bool
  let primaryAmount: String
  let secondaryAmounts: [String]
  let breakdown: String?
  let shortMenuText: String

  static func parse(_ detail: String) -> DeepSeekBalanceInfo {
    let parts = detail.components(separatedBy: " · ").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    let isAvailable = !(parts.first?.contains("不足") ?? false)
    let balanceParts = parts.filter { $0 != "可用" && $0 != "余额不足" }
    guard let first = balanceParts.first else {
      return DeepSeekBalanceInfo(
        isAvailable: isAvailable, primaryAmount: detail.isEmpty ? "—" : detail,
        secondaryAmounts: [], breakdown: nil, shortMenuText: "—")
    }

    func prettifyCurrency(_ raw: String) -> String {
      let base = raw.components(separatedBy: "（").first?.trimmingCharacters(in: .whitespaces) ?? raw
      if base.hasPrefix("CNY ") { return "¥ " + base.dropFirst(4) }
      if base.hasPrefix("USD ") { return "$ " + base.dropFirst(4) }
      return base
    }

    func extractBreakdown(_ raw: String) -> String? {
      guard let open = raw.firstIndex(of: "（"), let close = raw.lastIndex(of: "）"),
        open < close
      else { return nil }
      return String(raw[raw.index(after: open)..<close]).replacingOccurrences(of: "，", with: " · ")
    }

    let primary = prettifyCurrency(first)
    let secondary = balanceParts.dropFirst().map { prettifyCurrency($0) }
    let breakdown = extractBreakdown(first)
    let menuCompact = primary.replacingOccurrences(of: " ", with: "")
    return DeepSeekBalanceInfo(
      isAvailable: isAvailable, primaryAmount: primary, secondaryAmounts: secondary,
      breakdown: breakdown, shortMenuText: menuCompact)
  }
}

// MARK: - Reusable Micro Components

enum BadgeTone {
  case neutral, teal, coral, indigo, blue, green, amber, red

  var fg: Color {
    switch self {
    case .neutral: AppTheme.textSecondary
    case .teal: AppTheme.tealText
    case .coral: AppTheme.coralText
    case .indigo: AppTheme.indigoText
    case .blue: AppTheme.blueText
    case .green: AppTheme.greenText
    case .amber: AppTheme.amberText
    case .red: AppTheme.redText
    }
  }

  var bg: Color {
    switch self {
    case .neutral: AppTheme.segmentTrack
    case .teal: AppTheme.tealSoft
    case .coral: AppTheme.coralSoft
    case .indigo: AppTheme.indigoSoft
    case .blue: AppTheme.blueSoft
    case .green: AppTheme.greenSoft
    case .amber: AppTheme.amberSoft
    case .red: AppTheme.redSoft
    }
  }

  var border: Color {
    switch self {
    case .neutral: AppTheme.border
    case .teal: AppTheme.teal.opacity(0.32)
    case .coral: AppTheme.coral.opacity(0.35)
    case .indigo: AppTheme.indigo.opacity(0.32)
    case .blue: AppTheme.accent.opacity(0.32)
    case .green: AppTheme.green.opacity(0.32)
    case .amber: AppTheme.amber.opacity(0.35)
    case .red: AppTheme.red.opacity(0.35)
    }
  }
}

struct BadgePill: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let text: String
  var icon: String? = nil
  var tone: BadgeTone = .neutral
  var compact: Bool = false

  var body: some View {
    HStack(spacing: scaled(compact ? 3 : 3.5, factor: uiScale)) {
      if let icon {
        Image(systemName: icon)
          .font(.system(size: scaled(compact ? 10 : 10.5, factor: uiScale), weight: .semibold))
      }
      Text(text)
        .font(.system(size: scaled(compact ? 11 : 11.5, factor: uiScale), weight: .semibold))
        .lineLimit(1)
    }
    .foregroundStyle(tone.fg)
    .padding(.horizontal, scaled(compact ? 6.5 : 8, factor: uiScale))
    .padding(.vertical, scaled(compact ? 2.5 : 3, factor: uiScale))
    .background(tone.bg, in: Capsule())
    .overlay(Capsule().strokeBorder(tone.border, lineWidth: 0.75))
  }
}

struct StatusLED: View {
  @Environment(\.uiScaleFactor) private var uiScale
  enum State { case ok, warn, error, inactive }
  let state: State
  var size: CGFloat = 7.5

  private var color: Color {
    switch state {
    case .ok: AppTheme.green
    case .warn: AppTheme.amber
    case .error: AppTheme.red
    case .inactive: AppTheme.textTertiary.opacity(0.55)
    }
  }

  var body: some View {
    let s = scaled(size, factor: uiScale)
    Circle()
      .fill(color)
      .frame(width: s, height: s)
      .shadow(color: state == .inactive ? .clear : color.opacity(0.55), radius: 2.5)
  }
}

struct QuotaProgressBar: View {
  @Environment(\.uiScaleFactor) private var uiScale
  @Environment(\.colorScheme) private var colorScheme
  let remaining: Double
  let brand: ProviderBrand
  var threshold: Double = 15.0
  var height: CGFloat = 7
  var timeMarkerFraction: Double? = nil

  private var clamped: Double {
    min(100, max(0, remaining))
  }

  private var fillStyle: AnyShapeStyle {
    if threshold >= 0 {
      if clamped <= max(5, threshold * 0.5) {
        return AnyShapeStyle(
          LinearGradient(
            colors: [Color(red: 0.86, green: 0.15, blue: 0.15), Color(red: 0.97, green: 0.44, blue: 0.44)],
            startPoint: .leading, endPoint: .trailing))
      }
      if clamped <= threshold {
        return AnyShapeStyle(
          LinearGradient(
            colors: [Color(red: 0.85, green: 0.47, blue: 0.02), Color(red: 0.98, green: 0.75, blue: 0.14)],
            startPoint: .leading, endPoint: .trailing))
      }
    }
    return AnyShapeStyle(brand.barGradient)
  }

  var body: some View {
    let h = (scaled(height, factor: uiScale) * 2).rounded() / 2
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(AppTheme.progressTrack)
          .frame(height: h)
        Capsule()
          .fill(fillStyle)
          .frame(
            width: max(clamped > 0 ? h : 0, proxy.size.width * (clamped / 100.0)),
            height: h
          )
      }
      .frame(width: proxy.size.width, height: h, alignment: .leading)
      .overlay(alignment: .leading) {
        if let marker = timeMarkerFraction {
          let clampedMarker = min(0.97, max(0.03, marker))
          let xPos = proxy.size.width * clampedMarker
          RoundedRectangle(cornerRadius: 0.75)
            .fill(colorScheme == .dark ? Color.white.opacity(0.90) : Color(red: 0.10, green: 0.13, blue: 0.20).opacity(0.78))
            .frame(width: 1.5, height: h + 3)
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 0.8)
            .offset(x: xPos - 0.75)
        }
      }
      .frame(maxHeight: .infinity, alignment: .center)
    }
    .frame(height: h)
  }
}

struct CacheHitMissBar: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let hits: Int
  let missed: Int
  var height: CGFloat = 10

  private var total: Int { hits + missed }
  private var hitFraction: Double {
    guard total > 0 else { return 0 }
    return Double(hits) / Double(total)
  }

  var body: some View {
    let h = scaled(height, factor: uiScale)
    VStack(alignment: .leading, spacing: scaled(7, factor: uiScale)) {
      GeometryReader { proxy in
        if total > 0 {
          HStack(spacing: 1.5) {
            RoundedRectangle(cornerRadius: h / 2)
              .fill(
                LinearGradient(
                  colors: [Color(red: 0.09, green: 0.64, blue: 0.29), Color(red: 0.13, green: 0.77, blue: 0.37)],
                  startPoint: .leading, endPoint: .trailing)
              )
              .frame(width: max(0, (proxy.size.width - 1.5) * hitFraction))
            RoundedRectangle(cornerRadius: h / 2)
              .fill(
                LinearGradient(
                  colors: [Color(red: 0.85, green: 0.47, blue: 0.02), Color(red: 0.96, green: 0.62, blue: 0.04)],
                  startPoint: .leading, endPoint: .trailing)
              )
              .frame(maxWidth: .infinity)
          }
          .clipShape(Capsule())
        } else {
          Capsule().fill(AppTheme.progressTrack)
        }
      }
      .frame(height: h)

      HStack {
        HStack(spacing: 5) {
          Circle().fill(AppTheme.green).frame(width: scaled(7, factor: uiScale), height: scaled(7, factor: uiScale))
          Text("命中 \(total > 0 ? percent(hitFraction) : "—")")
            .fontWeight(.semibold)
            .foregroundStyle(AppTheme.greenText)
          Text("· \(compact(hits))")
            .foregroundStyle(AppTheme.textSecondary)
        }
        Spacer()
        HStack(spacing: 5) {
          Circle().fill(AppTheme.amber).frame(width: scaled(7, factor: uiScale), height: scaled(7, factor: uiScale))
          Text("未命中 \(total > 0 ? percent(1 - hitFraction) : "—")")
            .fontWeight(.semibold)
            .foregroundStyle(AppTheme.amberText)
          Text("· \(compact(missed))")
            .foregroundStyle(AppTheme.textSecondary)
        }
      }
      .font(.system(size: scaled(12, factor: uiScale)).monospacedDigit())
    }
  }
}

struct SurfaceCard<Content: View>: View {
  var padding: CGFloat = 13
  var cornerRadius: CGFloat = 11
  var background: Color = AppTheme.surface
  var border: Color = AppTheme.border
  var fillHeight: Bool = false
  @ViewBuilder var content: () -> Content

  var body: some View {
    content()
      .frame(
        maxWidth: fillHeight ? .infinity : nil,
        maxHeight: fillHeight ? .infinity : nil,
        alignment: .topLeading
      )
      .padding(padding)
      .background(background, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .strokeBorder(border, lineWidth: 1)
      )
  }
}

/// Wrapping horizontal chip layout for multi-account pills and tags.
struct WrappingHStack: Layout {
  var spacing: CGFloat = 6
  var rowSpacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maxWidth = proposal.width ?? .greatestFiniteMagnitude
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var usedWidth: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > maxWidth {
        x = 0
        y += rowHeight + rowSpacing
        rowHeight = 0
      }
      x += size.width
      usedWidth = max(usedWidth, x)
      x += spacing
      rowHeight = max(rowHeight, size.height)
    }
    return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    var y = bounds.minY
    var rowHeight: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX && x + size.width > bounds.maxX {
        x = bounds.minX
        y += rowHeight + rowSpacing
        rowHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
  }
}
