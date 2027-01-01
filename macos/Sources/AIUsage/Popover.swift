import AppKit
import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - Single-Image Menu Bar Strip Renderer (Fixes NSStatusBarButton multi-child truncation)

struct MenuBarItemEntry: Identifiable, Hashable {
  let id: String
  let brand: ProviderBrand
  let valueText: String
  let isLow: Bool
  let hasError: Bool
}

@MainActor
enum MenuBarStripRenderer {
  private static var cache: [String: NSImage] = [:]
  private static var order: [String] = []
  private static let maxEntries = 8

  static func render(
    mode: MenuBarDisplayMode,
    entries: [MenuBarItemEntry],
    colorScheme: ColorScheme
  ) -> NSImage {
    let key =
      "\(mode.rawValue)|\(colorScheme == .dark ? "d" : "l")|"
      + entries.map { "\($0.brand.rawValue):\($0.valueText):\($0.isLow ? 1 : 0):\($0.hasError ? 1 : 0)" }
      .joined(separator: ",")

    if let cached = cache[key] {
      return cached
    }

    let content = MenuBarStripContent(mode: mode, entries: entries, colorScheme: colorScheme)
      .frame(height: 20, alignment: .center)
      .fixedSize()
      .environment(\.colorScheme, colorScheme)

    let scale: CGFloat = 2.0
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale

    let image: NSImage
    // Render the small status strip directly into a 2x bitmap.
    var bitmap: CGImage?
    renderer.render(rasterizationScale: scale) { size, draw in
      guard let context = CGContext(
        data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return }
      context.scaleBy(x: scale, y: scale)
      draw(context)
      bitmap = context.makeImage()
    }
    if let cgImage = bitmap ?? renderer.cgImage {
      let logicalSize = NSSize(
        width: max(18, CGFloat(cgImage.width) / scale),
        height: max(18, CGFloat(cgImage.height) / scale)
      )
      let nsImage = NSImage(cgImage: cgImage, size: logicalSize)
      nsImage.isTemplate = false
      image = nsImage
    } else {
      let fallback = NSImage(size: NSSize(width: 20, height: 20))
      fallback.isTemplate = false
      image = fallback
    }

    cache[key] = image
    order.append(key)
    if order.count > maxEntries {
      let oldest = order.removeFirst()
      cache.removeValue(forKey: oldest)
    }
    return image
  }
}

private struct MenuBarStripContent: View {
  let mode: MenuBarDisplayMode
  let entries: [MenuBarItemEntry]
  let colorScheme: ColorScheme

  private var primaryTextColor: Color {
    colorScheme == .dark ? Color.white : Color(red: 0.08, green: 0.10, blue: 0.14)
  }

  private var separatorColor: Color {
    colorScheme == .dark ? Color.white.opacity(0.42) : Color.black.opacity(0.32)
  }

  private var warningColor: Color {
    colorScheme == .dark
      ? Color(red: 1.0, green: 0.72, blue: 0.22)
      : Color(red: 0.80, green: 0.40, blue: 0.0)
  }

  var body: some View {
    Group {
      switch mode {
      case .multiProvider:
        HStack(alignment: .center, spacing: 6) {
          ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
            if idx > 0 {
              Circle()
                .fill(separatorColor)
                .frame(width: 3, height: 3)
            }
            HStack(alignment: .center, spacing: 4) {
              ProviderLogo(brand: entry.brand, size: 15.5)
              Text(entry.valueText)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(entry.isLow || entry.hasError ? warningColor : primaryTextColor)
            }
          }
        }

      case .singleText:
        if let entry = entries.first {
          HStack(alignment: .center, spacing: 5) {
            ProviderLogo(brand: entry.brand, size: 15.5)
            Text(entry.valueText)
              .font(.system(size: 13, weight: .semibold).monospacedDigit())
              .foregroundStyle(entry.isLow || entry.hasError ? warningColor : primaryTextColor)
          }
        }

      case .iconsOnly:
        HStack(alignment: .center, spacing: 5) {
          ForEach(entries) { entry in
            ProviderLogo(brand: entry.brand, size: 15.5)
              .opacity(entry.hasError ? 0.6 : 1.0)
          }
          if entries.contains(where: { $0.isLow || $0.hasError }) {
            Image(systemName: "exclamationmark.circle.fill")
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(warningColor)
          }
        }
      }
    }
    .padding(.horizontal, 2)
  }
}

// MARK: - Menu Bar Status Item

struct MenuLabel: View {
  @Environment(\.openWindow) private var openWindow
  @Environment(Dashboard.self) var d
  @Environment(\.colorScheme) private var colorScheme

  private func resolveEntry(for providerKey: String) -> MenuBarItemEntry {
    let brand = ProviderBrand.from(providerKey)
    switch brand {
    case .codex:
      let q = d.codexQuota
      let b = q?.buckets.first
      let err = d.errors["codex"] != nil
      if let b {
        let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
        return MenuBarItemEntry(
          id: providerKey, brand: .codex, valueText: "\(pct)%" + (err ? "!" : ""),
          isLow: b.remaining <= d.prefs.threshold, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .codex, valueText: err ? "!" : "—", isLow: false, hasError: err)

    case .claude:
      let list = d.claudeAccountQuotas
      let target = d.prefs.activeClaudeAccount
      let q =
        (!target.isEmpty
          ? list.first(where: {
            $0.id == target || $0.accountId == target || $0.accountLabel == target
          })
          : nil)
        ?? list.first
      let b = q.flatMap { orderedBuckets($0.buckets).first }
      let err = d.errors["claude"] != nil
      if let b {
        let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
        return MenuBarItemEntry(
          id: providerKey, brand: .claude, valueText: "\(pct)%" + (err ? "!" : ""),
          isLow: b.remaining <= d.prefs.threshold, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .claude, valueText: err ? "!" : "—", isLow: false, hasError: err)

    case .agy:
      let list = d.agyAccountQuotas
      let q = list.first(where: { $0.id == d.prefs.activeAgyAccount }) ?? list.first
      let b = q?.buckets.first
      let err = d.errors["agy"] != nil
      if let b {
        let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
        return MenuBarItemEntry(
          id: providerKey, brand: .agy, valueText: "\(pct)%" + (err ? "!" : ""),
          isLow: b.remaining <= d.prefs.threshold, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .agy, valueText: err ? "!" : "—", isLow: false, hasError: err)

    case .gemini:
      let q = d.geminiWebQuotas.first
      let b = q?.buckets.first
      let err = d.enabled.filter { $0.hasPrefix("web-") }.contains { d.errors[$0] != nil }
      if let b {
        let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
        return MenuBarItemEntry(
          id: providerKey, brand: .gemini, valueText: "\(pct)%" + (err ? "!" : ""),
          isLow: b.remaining <= d.prefs.threshold, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .gemini, valueText: err ? "!" : "—", isLow: false, hasError: err)

    case .deepseek:
      let q = d.deepSeekQuota
      let err = d.errors["deepseek"] != nil
      if let q {
        let info = DeepSeekBalanceInfo.parse(q.detail)
        return MenuBarItemEntry(
          id: providerKey, brand: .deepseek, valueText: info.shortMenuText + (err ? "!" : ""),
          isLow: !info.isAvailable, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .deepseek, valueText: err ? "!" : "—", isLow: false, hasError: err)

    case .other:
      let q = d.visible.first { $0.id == providerKey }
      let b = q?.buckets.first
      let err = d.errors[providerKey] != nil
      if let b {
        let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
        return MenuBarItemEntry(
          id: providerKey, brand: .other, valueText: "\(pct)%" + (err ? "!" : ""),
          isLow: b.remaining <= d.prefs.threshold, hasError: err)
      }
      return MenuBarItemEntry(
        id: providerKey, brand: .other, valueText: err ? "!" : "—", isLow: false, hasError: err)
    }
  }

  private var multiEntries: [MenuBarItemEntry] {
    let rawKeys = d.prefs.menuProviders.isEmpty ? [d.prefs.selected] : d.prefs.menuProviders
    let keys = rawKeys.filter { d.isProviderVisible($0) }
    if !keys.isEmpty {
      return keys.map { resolveEntry(for: $0) }
    }
    if let first = d.visible.first {
      return [resolveEntry(for: first.id)]
    }
    return [MenuBarItemEntry(id: "empty", brand: .other, valueText: "AI", isLow: false, hasError: false)]
  }

  private var singleEntry: MenuBarItemEntry {
    let id = d.prefs.selected
    let brand = ProviderBrand.from(id)
    let moduleKey: String = {
      switch brand {
      case .codex: "codex"
      case .claude: "claude"
      case .agy: "agy"
      case .gemini: "gemini"
      case .deepseek: "deepseek"
      case .other: id
      }
    }()
    guard d.isProviderVisible(moduleKey) else {
      if let first = d.visible.first { return resolveEntry(for: first.id) }
      return MenuBarItemEntry(id: "empty", brand: .other, valueText: "AI", isLow: false, hasError: false)
    }
    let err = d.errors[id] != nil
    if let b = d.selected {
      let pct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
      return MenuBarItemEntry(
        id: id, brand: brand, valueText: "\(pct)%" + (err ? "!" : ""),
        isLow: b.remaining <= d.prefs.threshold, hasError: err)
    }
    if brand == .deepseek, let q = d.deepSeekQuota {
      let info = DeepSeekBalanceInfo.parse(q.detail)
      return MenuBarItemEntry(
        id: id, brand: .deepseek, valueText: info.shortMenuText + (err ? "!" : ""),
        isLow: !info.isAvailable, hasError: err)
    }
    return resolveEntry(for: id)
  }

  private var activeEntries: [MenuBarItemEntry] {
    switch d.prefs.menuDisplayMode {
    case .multiProvider, .iconsOnly:
      return multiEntries
    case .singleText:
      return [singleEntry]
    }
  }

  private var accessibilityText: String {
    activeEntries.map { "\($0.brand.displayName) \($0.valueText)" }.joined(separator: ", ")
  }

  var body: some View {
    let image = MenuBarStripRenderer.render(
      mode: d.prefs.menuDisplayMode,
      entries: activeEntries,
      colorScheme: colorScheme
    )
    Image(nsImage: image)
      .accessibilityLabel(accessibilityText)
      .onAppear { WindowCheck.start(d, open: openWindow) }
  }
}

// MARK: - CC Switch-Style Flat Borderless Popover (First-Screen Zero Scroll)

struct Popover: View {
  @Environment(Dashboard.self) var d
  @Environment(\.openWindow) var open
  @Binding var tab: PopoverTab
  @State private var measuredHeight: CGFloat = 540

  enum PopoverTab: Int, CaseIterable, Identifiable {
    case quota = 0
    case window = 1
    case today = 2
    case perf = 3

    var id: Self { self }
    var title: String {
      switch self {
      case .quota: "额度"
      case .window: "窗口"
      case .today: "今日用量"
      case .perf: "性能"
      }
    }
  }

  private var uiScale: CGFloat {
    CGFloat(d.prefs.uiScale.factor)
  }

  private var popoverWidth: CGFloat {
    d.prefs.uiScale == .comfortable ? 436 : 404
  }

  private var isRefreshing: Bool {
    // Local history scans run independently of provider quota queries.
    !d.active.isEmpty
  }

  private func openMain(_ section: SectionID) {
    d.section = section
    open(id: "dashboard")
    NSApp.activate(ignoringOtherApps: true)
  }

  var body: some View {
    let screenCap = max(460, (NSScreen.main?.visibleFrame.height ?? 960) - 96)
    let isLarge = d.prefs.uiScale == .comfortable
    let chromeHeight: CGFloat = isLarge ? 142 : 128
    let preferredTotalCap: CGFloat = {
      if tab == .quota && d.prefs.popoverShowAllAgyAccounts && d.agyAccountQuotas.count > 1 {
        let extraAccounts = max(0, d.agyAccountQuotas.count - 2)
        let base: CGFloat = isLarge ? 860 : 780
        let perExtra: CGFloat = isLarge ? 112 : 98
        return min(screenCap, base + CGFloat(extraAccounts) * perExtra)
      }
      switch tab {
      case .quota: return isLarge ? 780 : 680
      case .window: return isLarge ? 780 : 680
      case .today: return isLarge ? 740 : 650
      case .perf: return isLarge ? 700 : 610
      }
    }()
    let scrollMax = max(280, min(screenCap, preferredTotalCap) - chromeHeight)
    let scrollIdeal = min(max(260, ceil(measuredHeight) + 16), scrollMax)

    VStack(spacing: 0) {
      // 1. Compact Brand & Actions Header
      HStack(spacing: 7) {
        AppBrandGlyph(size: scaled(20, factor: uiScale))
        Text("AI Usage")
          .font(.system(size: scaled(14, factor: uiScale), weight: .bold))
          .foregroundStyle(AppTheme.textPrimary)
        BadgePill(text: "本地只读", icon: "lock.shield.fill", tone: .green, compact: true)
          .help("100% 本地只读，零云端上传，绝不修改任何 Agent 配置")
        Spacer()
        Button {
          d.refresh(manual: true)
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
            .foregroundStyle(isRefreshing ? AppTheme.accent : AppTheme.textSecondary)
            .frame(width: scaled(26, factor: uiScale), height: scaled(26, factor: uiScale))
            .plainHitTarget(cornerRadius: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("手动刷新所有额度")
        .accessibilityValue(isRefreshing ? "正在刷新" : "空闲")
        .help(isRefreshing ? "正在刷新额度…" : "手动刷新所有额度")

        Button {
          openMain(.settings)
        } label: {
          Image(systemName: "gearshape")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
            .frame(width: scaled(26, factor: uiScale), height: scaled(26, factor: uiScale))
            .plainHitTarget(cornerRadius: 6)
        }
        .buttonStyle(.plain)
        .help("打开设置")
      }
      .padding(.horizontal, 14)
      .padding(.top, 10)
      .padding(.bottom, 8)

      Rectangle().fill(AppTheme.borderSoft).frame(height: 1)

      // 2. Flat 4-Segment Navigation
      HStack(spacing: 2) {
        ForEach(PopoverTab.allCases) { item in
          let active = tab == item
          Button {
            tab = item
          } label: {
            Text(item.title)
              .font(.system(size: scaled(12, factor: uiScale), weight: active ? .semibold : .medium))
              .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
              .lineLimit(1)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 5)
              .background(
                active ? AppTheme.segmentActive : Color.clear,
                in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
              )
              .shadow(color: active ? Color.black.opacity(0.12) : .clear, radius: 1, y: 0.5)
              .plainHitTarget(cornerRadius: 6.5, showHoverEffect: !active)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(2.5)
      .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
      .padding(.horizontal, 14)
      .padding(.vertical, 7)

      Rectangle().fill(AppTheme.borderSoft).frame(height: 1)

      // 3. Flat Borderless Content Area (Zero Scroll on First Screen)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          switch tab {
          case .quota:
            popoverQuotaSection
          case .window:
            PopoverQuotaWindowSection(openTimeline: { openMain(.timeline) })
          case .today:
            popoverTodaySection
          case .perf:
            popoverPerfSection
          }
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          measuredHeight = $0
        }
      }
      .frame(height: scrollIdeal)

      Rectangle().fill(AppTheme.borderSoft).frame(height: 1)

      // 4. Compact Bottom Health & Action Footer
      HStack(spacing: 8) {
        let health = d.dataSourceHealthCount
        HStack(spacing: 5) {
          StatusLED(
            state: health.total == 0
              ? .warn
              : (d.errors.isEmpty && health.healthy > 0 ? .ok : (health.healthy > 0 ? .warn : .error)),
            size: 6.5)
          if isRefreshing {
            Text("正在刷新…")
              .foregroundStyle(AppTheme.textSecondary)
          } else {
            let timeStr = (d.visible.map(\.time).max() ?? d.lastScan)?.formatted(
              date: .omitted, time: .shortened)
            Text("\(health.healthy)/\(health.total) 正常" + (timeStr.map { " · \($0)" } ?? ""))
              .foregroundStyle(AppTheme.textSecondary)
          }
        }
        .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
        .lineLimit(1)

        Spacer(minLength: 4)

        Button {
          openMain(.home)
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "macwindow")
              .font(.system(size: scaled(11, factor: uiScale)))
            Text("打开主窗口")
              .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
          }
          .foregroundStyle(AppTheme.textPrimary)
          .padding(.horizontal, 9)
          .padding(.vertical, 4.5)
          .background(AppTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .strokeBorder(AppTheme.border, lineWidth: 0.75)
          )
          .plainHitTarget(cornerRadius: 6)
        }
        .buttonStyle(.plain)

        Button {
          NSApp.terminate(nil)
        } label: {
          Image(systemName: "power")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
            .frame(width: scaled(25, factor: uiScale), height: scaled(25, factor: uiScale))
            .plainHitTarget(cornerRadius: 6)
        }
        .buttonStyle(.plain)
        .help("退出应用 (⌘Q)")
        .keyboardShortcut("q")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(AppTheme.toolbarBackground)
    }
    .frame(width: popoverWidth)
    .background(AppTheme.popoverBackground)
    .environment(\.uiScaleFactor, uiScale)
    .preferredColorScheme(AppTheme.colorScheme(for: d.prefs.appearance))
    .onAppear {
      d.setPopoverOpen(true)
    }
    .onDisappear {
      d.setPopoverOpen(false)
    }
  }

  // MARK: - Popover Tab 1: Flat CC Switch Quota Sections

  @ViewBuilder
  private var popoverQuotaSection: some View {
    let showCodex = d.isProviderVisible("codex") && (d.prefs.sources.contains("codex") || d.codexQuota != nil)
    let showClaude = d.isProviderVisible("claude") && (d.prefs.sources.contains("claude") || !d.claudeAccountQuotas.isEmpty)
    let showAgy = d.isProviderVisible("agy") && (d.prefs.sources.contains("agy") || !d.agyAccountQuotas.isEmpty)
    let showGemini = d.isProviderVisible("gemini") && (!d.geminiWebQuotas.isEmpty || !d.prefs.slots.isEmpty)
    let showDeepSeek = d.isProviderVisible("deepseek") && (d.prefs.sources.contains("deepseek") || d.deepSeekQuota != nil)

    if !showCodex && !showClaude && !showAgy && !showGemini && !showDeepSeek {
      VStack(spacing: 10) {
        Image(systemName: "gauge.with.dots.needle.33percent")
          .font(.system(size: scaled(24, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
        Text("尚未启用额度监控源")
          .font(.system(size: scaled(13.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Text("前往「设置」开启 Codex、Claude Code、Antigravity、Gemini 网页或 DeepSeek 余额查询。")
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
          .multilineTextAlignment(.center)
        Button("打开设置") { openMain(.settings) }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
      }
      .frame(maxWidth: .infinity)
      .padding(24)
    } else {
      var sections: [String] {
        var list: [String] = []
        if showCodex { list.append("codex") }
        if showClaude { list.append("claude") }
        if showAgy { list.append("agy") }
        if showGemini { list.append("gemini") }
        if showDeepSeek { list.append("deepseek") }
        return list
      }
      ForEach(Array(sections.enumerated()), id: \.element) { idx, key in
        if idx > 0 {
          Rectangle()
            .fill(AppTheme.borderSoft)
            .frame(height: 1)
            .padding(.horizontal, 14)
        }
        switch key {
        case "codex":
          flatCodexSection
        case "claude":
          flatClaudeSection
        case "agy":
          flatAgySection
        case "gemini":
          flatGeminiSection
        case "deepseek":
          flatDeepSeekSection
        default:
          EmptyView()
        }
      }
    }
  }

  private var flatCodexSection: some View {
    let q = d.codexQuota
    let err = d.errors["codex"]
    let isLoading = d.active.contains("codex")
    let plan = q.flatMap { popoverPlanBadge(from: $0.detail) }
    let ordered = q.map { orderedBuckets($0.buckets) } ?? []
    let burnBucket = ordered.first { burnRateText($0, now: d.now) != nil }

    return VStack(alignment: .leading, spacing: 5.5) {
      HStack(spacing: 6) {
        ProviderLogo(brand: .codex, size: scaled(15, factor: uiScale))
        Text("Codex")
          .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        if let plan {
          Text(plan)
            .font(.system(size: scaled(10.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.tealText)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(AppTheme.tealSoft, in: Capsule())
        }
        Spacer(minLength: 4)
        if let burnBucket {
          burnRateMicroBadge(for: burnBucket, brand: .codex)
        }
        if isLoading {
          ProgressView().controlSize(.mini)
        } else if let q {
          Text(q.time, style: .time)
            .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
            .foregroundStyle(AppTheme.textTertiary)
        }
      }

      if !ordered.isEmpty {
        VStack(spacing: 4.5) {
          ForEach(Array(ordered.enumerated()), id: \.offset) { _, b in
            flatSingleLineBucketRow(
              label: shortWindowLabel(b.name), labelWidth: scaled(68, factor: uiScale),
              bucket: b, brand: .codex)
          }
        }
      } else if let err {
        flatErrorInline(err)
      } else {
        Text(isLoading ? "正在查询 Codex 额度…" : "等待首次刷新")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  private var flatClaudeSection: some View {
    let accounts = d.claudeAccountQuotas
    let err = d.errors["claude"]
    let isLoading = d.active.contains("claude")
    let selectedAcc: Quota? = {
      guard !accounts.isEmpty else { return nil }
      let target = d.prefs.activeClaudeAccount
      if !target.isEmpty,
        let hit = accounts.first(where: {
          $0.id == target || $0.accountId == target || $0.accountLabel == target
        })
      {
        return hit
      }
      return accounts.first
    }()
    let plan = selectedAcc.flatMap { popoverPlanBadge(from: $0.detail) }
    let sourceTag = selectedAcc?.sourceTag ?? (selectedAcc != nil ? ClaudeQuota.cacheTag : nil)
    let ordered = selectedAcc.map { orderedBuckets($0.buckets) } ?? []
    let burnBucket = ordered.first { burnRateText($0, now: d.now) != nil }

    let claudeAliasChars = accounts.enumerated().reduce(0) {
      $0 + popoverClaudeName($1.element, index: $1.offset).count
    }
    let useDedicatedClaudeSwitcher = accounts.count > 3 || claudeAliasChars > 10

    return VStack(alignment: .leading, spacing: 5.5) {
      if accounts.count > 1 {
        if useDedicatedClaudeSwitcher {
          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
              claudeHeaderIdentity(plan: plan, sourceTag: sourceTag)
              Spacer(minLength: 4)
              if let burnBucket {
                burnRateMicroBadge(for: burnBucket, brand: .claude)
              }
              claudeHeaderTrailing(selectedAcc: selectedAcc, isLoading: isLoading)
            }
            ViewThatFits(in: .horizontal) {
              claudeAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: true)
              ScrollView(.horizontal, showsIndicators: false) {
                claudeAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: false)
              }
            }
          }
        } else {
          HStack(spacing: 5) {
            claudeHeaderIdentity(plan: plan, sourceTag: sourceTag)
            Spacer(minLength: 4)
            claudeAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: false)
              .fixedSize(horizontal: true, vertical: false)
            claudeHeaderTrailing(selectedAcc: selectedAcc, isLoading: isLoading)
          }
        }
      } else {
        HStack(spacing: 6) {
          claudeHeaderIdentity(plan: plan, sourceTag: sourceTag)
          Spacer(minLength: 4)
          if let burnBucket {
            burnRateMicroBadge(for: burnBucket, brand: .claude)
          }
          claudeHeaderTrailing(selectedAcc: selectedAcc, isLoading: isLoading)
        }
      }

      if !ordered.isEmpty {
        VStack(spacing: 4.5) {
          ForEach(Array(ordered.enumerated()), id: \.offset) { _, b in
            flatSingleLineBucketRow(
              label: claudeBucketDisplayLabel(b.name), labelWidth: scaled(68, factor: uiScale),
              bucket: b, brand: .claude)
          }
        }
      } else if let err {
        flatErrorInline(err)
      } else {
        Text(isLoading ? "正在读取 Claude Code 本地缓存…" : "使用 Claude Code 后自动读取本地额度缓存")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  @ViewBuilder
  private func claudeHeaderIdentity(plan: String?, sourceTag: String?) -> some View {
    ProviderLogo(brand: .claude, size: scaled(15, factor: uiScale))
    Text("Claude Code")
      .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
      .foregroundStyle(AppTheme.textPrimary)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
    if let plan {
      Text(plan)
        .font(.system(size: scaled(10.5, factor: uiScale), weight: .semibold))
        .foregroundStyle(AppTheme.coralText)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(AppTheme.coralSoft, in: Capsule())
    }
    if let sourceTag, !sourceTag.isEmpty {
      Text(sourceTag)
        .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
        .foregroundStyle(AppTheme.textSecondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(AppTheme.segmentTrack, in: Capsule())
    }
  }

  @ViewBuilder
  private func claudeHeaderTrailing(selectedAcc: Quota?, isLoading: Bool) -> some View {
    if isLoading {
      ProgressView().controlSize(.mini)
    } else if let selectedAcc {
      Text(selectedAcc.time, style: .time)
        .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
        .foregroundStyle(selectedAcc.isStale ? AppTheme.amberText : AppTheme.textTertiary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  private func claudeAccountSwitcherTrack(
    accounts: [Quota], selectedAcc: Quota?, fillWidth: Bool
  ) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
        let active = acc.id == selectedAcc?.id
        Button {
          d.prefs.activeClaudeAccount = acc.id
        } label: {
          Text(popoverClaudeName(acc, index: idx))
            .font(.system(size: scaled(10.5, factor: uiScale), weight: active ? .semibold : .medium))
            .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, fillWidth ? 7 : 5.5)
            .padding(.vertical, 2.5)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .background(
              active ? AppTheme.segmentActive : Color.clear,
              in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .plainHitTarget(cornerRadius: 4.5, showHoverEffect: !active)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  private var flatAgySection: some View {
    let accounts = d.agyAccountQuotas
    let err = d.errors["agy"]
    let isLoading = d.active.contains("agy")
    let selectedAcc: Quota? = {
      guard !accounts.isEmpty else { return nil }
      let target = d.prefs.activeAgyAccount
      if !target.isEmpty,
        let hit = accounts.first(where: { $0.id == target || $0.accountId == target || $0.accountLabel == target })
      {
        return hit
      }
      return accounts.first
    }()
    let showAll = d.prefs.popoverShowAllAgyAccounts && accounts.count > 1
    let selectedBuckets = selectedAcc.map { orderedAgyBuckets($0.buckets) } ?? []
    let selectedBurnBucket = selectedBuckets.first { burnRateText($0, now: d.now) != nil }
    let agyAliasChars = accounts.enumerated().reduce(0) {
      $0 + popoverAgyName($1.element, index: $1.offset).count
    }
    // Keep inline compact switcher stable for <= 3 accounts so switching never jumps layout;
    // expand to a full-width switcher row once there are > 3 accounts (or extra-long labels).
    let useDedicatedSwitcherRow = accounts.count > 3 || agyAliasChars > 12

    return VStack(alignment: .leading, spacing: 5.5) {
      if !showAll && accounts.count > 1 {
        if useDedicatedSwitcherRow {
          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
              agyHeaderIdentity(showAll: false, accountsCount: accounts.count, selectedAcc: selectedAcc)
              Spacer(minLength: 4)
              if let selectedBurnBucket {
                burnRateMicroBadge(for: selectedBurnBucket, brand: .agy)
              }
              agyHeaderTrailing(showAll: false, selectedAcc: selectedAcc, isLoading: isLoading)
            }

            ViewThatFits(in: .horizontal) {
              agyAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: true)
              ScrollView(.horizontal, showsIndicators: false) {
                agyAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: false)
              }
            }
          }
        } else {
          HStack(spacing: 5) {
            agyHeaderIdentity(showAll: false, accountsCount: accounts.count, selectedAcc: selectedAcc)
            Spacer(minLength: 4)
            agyAccountSwitcherTrack(accounts: accounts, selectedAcc: selectedAcc, fillWidth: false)
              .fixedSize(horizontal: true, vertical: false)
            agyHeaderTrailing(showAll: false, selectedAcc: selectedAcc, isLoading: isLoading)
          }
        }
      } else {
        HStack(spacing: 6) {
          agyHeaderIdentity(showAll: showAll, accountsCount: accounts.count, selectedAcc: selectedAcc)
          Spacer(minLength: 4)
          if !showAll, let selectedBurnBucket {
            burnRateMicroBadge(for: selectedBurnBucket, brand: .agy)
          }
          agyHeaderTrailing(showAll: showAll, selectedAcc: selectedAcc, isLoading: isLoading)
        }
      }

      if showAll {
        let dense = accounts.count >= 3
        VStack(alignment: .leading, spacing: dense ? 5 : 7) {
          ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
            let isActive = acc.id == selectedAcc?.id
            let accBuckets = orderedAgyBuckets(acc.buckets)
            let accBurn = accBuckets.first { burnRateText($0, now: d.now) != nil }
            VStack(alignment: .leading, spacing: dense ? 3 : 4) {
              HStack(spacing: 5) {
                Text(popoverAgyName(acc, index: idx))
                  .font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
                  .foregroundStyle(isActive ? AppTheme.indigoText : AppTheme.textSecondary)
                if let tag = acc.sourceTag, !tag.isEmpty {
                  Text("· \(tag)")
                    .font(.system(size: scaled(10.5, factor: uiScale)))
                    .foregroundStyle(AppTheme.textTertiary)
                }
                Spacer()
                if let accBurn {
                  burnRateMicroBadge(for: accBurn, brand: .agy)
                }
                Text(acc.time, style: .time)
                  .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textTertiary)
              }
              ForEach(Array(accBuckets.enumerated()), id: \.offset) { _, b in
                flatSingleLineBucketRow(
                  label: agyBucketDisplayLabel(b.name), labelWidth: scaled(68, factor: uiScale),
                  bucket: b, brand: .agy, dense: dense)
              }
            }
            .padding(.horizontal, dense ? 7.5 : 8)
            .padding(.vertical, dense ? 4.5 : 6)
            .background(
              isActive ? AppTheme.indigoSoft.opacity(0.45) : AppTheme.surfaceSecondary.opacity(0.45),
              in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onTapGesture {
              d.prefs.activeAgyAccount = acc.id
            }
          }
        }
      } else if !selectedBuckets.isEmpty {
        VStack(spacing: 4.5) {
          ForEach(Array(selectedBuckets.enumerated()), id: \.offset) { _, b in
            flatSingleLineBucketRow(
              label: agyBucketDisplayLabel(b.name), labelWidth: scaled(68, factor: uiScale),
              bucket: b, brand: .agy)
          }
        }
      } else if let err {
        flatErrorInline(err)
      } else {
        Text(isLoading ? "正在读取 Antigravity 额度…" : "等待首次刷新")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  private var flatGeminiSection: some View {
    let list = d.geminiWebQuotas
    let webIds = d.enabled.filter { $0.hasPrefix("web-") }
    let isLoading = webIds.contains { d.active.contains($0) }
    let firstErr = webIds.compactMap { d.errors[$0] }.first
    let latestTime = list.map(\.time).max()
    let modeLabel = list.first?.sourceTag ?? d.prefs.geminiMode.label
    let geminiBurnBucket = list
      .flatMap { orderedBuckets($0.buckets) }
      .first { burnRateText($0, now: d.now) != nil }

    return VStack(alignment: .leading, spacing: 5.5) {
      HStack(spacing: 6) {
        ProviderLogo(brand: .gemini, size: scaled(15, factor: uiScale))
        Text("Gemini 网页")
          .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Text(modeLabel)
          .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.blueText)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 5.5)
          .padding(.vertical, 1.5)
          .background(AppTheme.blueSoft, in: Capsule())
        Spacer(minLength: 4)
        if let geminiBurnBucket {
          burnRateMicroBadge(for: geminiBurnBucket, brand: .gemini)
        }
        if isLoading {
          ProgressView().controlSize(.mini)
        } else if let latestTime {
          Text(latestTime, style: .time)
            .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
            .foregroundStyle(AppTheme.textTertiary)
        }
      }

      if !list.isEmpty {
        let rows = stride(from: 0, to: list.count, by: 2).map { start in
          (start: start, items: Array(list[start..<min(start + 2, list.count)]))
        }
        VStack(alignment: .leading, spacing: 7) {
          ForEach(rows, id: \.start) { row in
            if row.start > 0 {
              Rectangle()
                .fill(AppTheme.borderSoft)
                .frame(height: 1)
            }
            HStack(alignment: .top, spacing: 10) {
              ForEach(Array(row.items.enumerated()), id: \.element.id) { offset, acc in
                let idx = row.start + offset
                if offset > 0 {
                  Rectangle()
                    .fill(AppTheme.borderSoft)
                    .frame(width: 1)
                    .padding(.vertical, 2)
                }
                VStack(alignment: .leading, spacing: 4) {
                  HStack(spacing: 4) {
                    Text(popoverGeminiName(acc, index: idx))
                      .font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
                      .foregroundStyle(AppTheme.textSecondary)
                      .lineLimit(1)
                    if let tier = popoverPlanBadge(from: acc.detail) {
                      Text(tier)
                        .font(.system(size: scaled(10, factor: uiScale)))
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                  }
                  ForEach(Array(orderedBuckets(acc.buckets).prefix(2).enumerated()), id: \.offset) { _, b in
                    flatCompactHalfBucketRow(label: shortWindowLabel(b.name), bucket: b, brand: .gemini)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
              }
              if row.items.count == 1 && list.count > 2 {
                Color.clear.frame(width: 1)
                Color.clear.frame(maxWidth: .infinity)
              }
            }
          }
        }
      } else if let firstErr {
        flatErrorInline(firstErr)
      } else {
        Text(isLoading ? "正在查询 Gemini 网页额度…" : "未配置账号或等待刷新")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  @ViewBuilder
  private func burnRateMicroBadge(for bucket: Bucket, brand: ProviderBrand) -> some View {
    if let fullBurn = burnRateText(bucket, now: d.now), let rate = bucket.burnRatePerHour {
      let rateShort = rate >= 10 ? "~\(Int(rate.rounded()))%/h" : String(format: "~%.1f%%/h", rate)
      HStack(spacing: 2.5) {
        Image(systemName: "bolt.fill")
          .font(.system(size: scaled(9, factor: uiScale)))
        Text(rateShort)
          .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium).monospacedDigit())
          .lineLimit(1)
      }
      .fixedSize(horizontal: true, vertical: false)
      .foregroundStyle(brand.textColor)
      .padding(.horizontal, 5)
      .padding(.vertical, 1.5)
      .background(brand.softColor, in: Capsule())
      .help("\(brand == .claude ? claudeBucketDisplayLabel(bucket.name) : agyBucketDisplayLabel(bucket.name)) · \(fullBurn)")
    }
  }

  private var flatDeepSeekSection: some View {
    let q = d.deepSeekQuota
    let isLoading = d.active.contains("deepseek")
    let err = d.errors["deepseek"]

    return VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .center, spacing: 6) {
        ProviderLogo(brand: .deepseek, size: scaled(15, factor: uiScale))
        Text("DeepSeek")
          .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        if let q {
          let info = DeepSeekBalanceInfo.parse(q.detail)
          StatusLED(state: info.isAvailable ? .ok : .warn, size: 6)
        } else if err != nil {
          StatusLED(state: .error, size: 6)
        }
        if let tag = q?.sourceTag, !tag.isEmpty {
          Text(tag)
            .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.blueText)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(AppTheme.blueSoft, in: Capsule())
        }
        Spacer(minLength: 4)

        if isLoading {
          ProgressView().controlSize(.mini)
        } else if let q {
          let info = DeepSeekBalanceInfo.parse(q.detail)
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(info.primaryAmount)
              .font(.system(size: scaled(17.5, factor: uiScale), weight: .bold, design: .monospaced))
              .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
            if let sec = info.secondaryAmounts.first {
              Text(sec)
                .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium, design: .monospaced))
                .foregroundStyle(AppTheme.textSecondary)
            }
          }
        }
      }

      if let q {
        let info = DeepSeekBalanceInfo.parse(q.detail)
        HStack {
          Text(info.breakdown ?? "API 账户实时余额")
            .foregroundStyle(AppTheme.textTertiary)
            .lineLimit(1)
          Spacer()
          Text("\(info.isAvailable ? "余额充足" : "余额不足") · \(q.time.formatted(date: .omitted, time: .shortened))")
            .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
        }
        .font(.system(size: scaled(10.5, factor: uiScale)).monospacedDigit())
      } else if let err {
        flatErrorInline(err)
      } else {
        Text("在设置中配置 API Key 或开启 OpenCodex 降级")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  @ViewBuilder
  private func agyHeaderIdentity(showAll: Bool, accountsCount: Int, selectedAcc: Quota?) -> some View {
    ProviderLogo(brand: .agy, size: scaled(15, factor: uiScale))
    Text("Antigravity")
      .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
      .foregroundStyle(AppTheme.textPrimary)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
    if !showAll, let acc = selectedAcc, let tag = acc.sourceTag, !tag.isEmpty {
      Text(tag)
        .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
        .foregroundStyle(tag.contains("CLI") || tag.contains("实时") ? AppTheme.greenText : AppTheme.indigoText)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(
          tag.contains("CLI") || tag.contains("实时") ? AppTheme.greenSoft : AppTheme.indigoSoft,
          in: Capsule())
    } else if showAll {
      Text("\(accountsCount) 个账号")
        .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
        .foregroundStyle(AppTheme.indigoText)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(AppTheme.indigoSoft, in: Capsule())
    }
  }

  @ViewBuilder
  private func agyHeaderTrailing(showAll: Bool, selectedAcc: Quota?, isLoading: Bool) -> some View {
    if isLoading {
      ProgressView().controlSize(.mini)
    } else if !showAll, let acc = selectedAcc {
      Text(acc.time, style: .time)
        .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
        .foregroundStyle(AppTheme.textTertiary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  private func agyAccountSwitcherTrack(accounts: [Quota], selectedAcc: Quota?, fillWidth: Bool) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
        let active = acc.id == selectedAcc?.id
        Button {
          d.prefs.activeAgyAccount = acc.id
        } label: {
          Text(popoverAgyName(acc, index: idx))
            .font(.system(size: scaled(10.5, factor: uiScale), weight: active ? .semibold : .medium))
            .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, fillWidth ? 7 : 5.5)
            .padding(.vertical, 2.5)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .background(
              active ? AppTheme.segmentActive : Color.clear,
              in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .plainHitTarget(cornerRadius: 4.5, showHoverEffect: !active)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  /// Ultra-compact 1-line CC Switch style quota row:
  /// `[Label]  [████|░░░░]  66%   ↻2h34m`
  private func flatSingleLineBucketRow(
    label: String, labelWidth: CGFloat, bucket b: Bucket, brand: ProviderBrand, dense: Bool = false
  ) -> some View {
    let displayPct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
    let isLow = b.remaining <= d.prefs.threshold
    let marker = elapsedTimeRatio(for: b, now: d.now)
    let resetText: String = {
      if b.remaining >= 99.5 && b.reset == nil { return "满额" }
      guard b.reset != nil else { return "—" }
      return "↻\(compactCountdown(b.reset, now: d.now))"
    }()
    let helpText = burnRateText(b, now: d.now) ?? ""

    return HStack(spacing: 8) {
      Text(label)
        .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
        .foregroundStyle(AppTheme.textSecondary)
        .lineLimit(1)
        .frame(width: labelWidth, alignment: .leading)

      QuotaProgressBar(
        remaining: b.remaining,
        brand: brand,
        threshold: d.prefs.threshold,
        height: 6,
        timeMarkerFraction: marker
      )

      Text("\(displayPct)%")
        .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
        .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: scaled(40, factor: uiScale), alignment: .trailing)

      Text(resetText)
        .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
        .foregroundStyle(b.reset != nil ? AppTheme.textTertiary : AppTheme.greenText.opacity(0.85))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: scaled(50, factor: uiScale), alignment: .trailing)
    }
    .frame(height: scaled(dense ? 16 : 17.5, factor: uiScale))
    .help(helpText)
  }

  /// Ultra-compact 1-line row for side-by-side Gemini Web columns
  private func flatCompactHalfBucketRow(label: String, bucket b: Bucket, brand: ProviderBrand) -> some View {
    let displayPct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
    let isLow = b.remaining <= d.prefs.threshold
    let marker = elapsedTimeRatio(for: b, now: d.now)
    let resetText = b.reset != nil ? "↻\(compactCountdown(b.reset, now: d.now))" : "—"
    let helpText = burnRateText(b, now: d.now) ?? ""

    return HStack(spacing: 5) {
      Text(label)
        .font(.system(size: scaled(11, factor: uiScale), weight: .medium))
        .foregroundStyle(AppTheme.textSecondary)
        .frame(width: scaled(20, factor: uiScale), alignment: .leading)

      QuotaProgressBar(
        remaining: b.remaining,
        brand: brand,
        threshold: d.prefs.threshold,
        height: 6,
        timeMarkerFraction: marker
      )

      Text("\(displayPct)%")
        .font(.system(size: scaled(11, factor: uiScale), weight: .semibold).monospacedDigit())
        .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: scaled(34, factor: uiScale), alignment: .trailing)

      Text(resetText)
        .font(.system(size: scaled(10, factor: uiScale), design: .monospaced))
        .foregroundStyle(AppTheme.textTertiary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: scaled(42, factor: uiScale), alignment: .trailing)
    }
    .frame(height: scaled(16.5, factor: uiScale))
    .help(helpText)
  }

  private func flatErrorInline(_ message: String) -> some View {
    HStack(spacing: 5) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: scaled(10.5, factor: uiScale)))
      Text(message)
        .font(.system(size: scaled(11, factor: uiScale)))
        .lineLimit(1)
    }
    .foregroundStyle(AppTheme.amberText)
  }

  // MARK: - Popover Tab 2: Compact Zero-Scroll Today Usage

  @ViewBuilder
  private var popoverTodaySection: some View {
    let s = d.todaySummary
    let avgOut = s.measured > 0 ? s.output / s.measured : 0
    let costText = formatDisplayCosts(s.costs, currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)

    // 2x2 Flat Metric Grid
    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
      compactKPITile(
        label: "今日总输入", value: compact(s.input),
        sub: "计量 \(s.measured) / \(s.count) 次", valueColor: AppTheme.blueText)
      compactKPITile(
        label: "模型输出", value: compact(s.output),
        sub: avgOut > 0 ? "均单次 \(compact(avgOut)) tok" : "今日输出 Token",
        valueColor: AppTheme.purpleText)
      compactKPITile(
        label: "缓存命中率", value: percent(s.ratio),
        sub: "命中 \(compact(s.hits))", valueColor: AppTheme.greenText)
      compactKPITile(
        label: "估算费用", value: costText,
        sub: s.unpriced > 0 ? "含 \(s.unpriced) 条未定价" : "\(d.prefs.displayCurrency.label) · API 等价",
        valueColor: AppTheme.textPrimary)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)

    Rectangle().fill(AppTheme.borderSoft).frame(height: 1).padding(.horizontal, 14)

    // Compact Cache Hit / Miss Split
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("缓存命中 / 未命中")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Spacer()
        Text("按总输入 Token")
          .font(.system(size: scaled(10.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
      CacheHitMissBar(hits: s.hits, missed: s.missed, height: 7.5)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)

    Rectangle().fill(AppTheme.borderSoft).frame(height: 1).padding(.horizontal, 14)

    // Compact Provider Share List
    let sortedProviders = d.todayProviders.sorted { $0.value.input > $1.value.input }
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text("各供应商今日占比")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Spacer()
        Text("共 \(compact(s.input)) 输入")
          .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
          .foregroundStyle(AppTheme.textTertiary)
      }

      if sortedProviders.isEmpty {
        Text("今日暂无已观测的用量记录")
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 8)
      } else {
        let totalIn = max(1, s.input)
        VStack(spacing: 6) {
          ForEach(sortedProviders, id: \.key) { name, ps in
            let share = Double(ps.input) / Double(totalIn) * 100.0
            let brand = ProviderBrand.from(name)
            HStack(spacing: 8) {
              HStack(spacing: 5) {
                ProviderLogo(brand: brand, size: scaled(13.5, factor: uiScale))
                Text(name)
                  .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.textPrimary)
                  .lineLimit(1)
              }
              .frame(width: scaled(88, factor: uiScale), alignment: .leading)

              QuotaProgressBar(remaining: share, brand: brand, threshold: -1, height: 6)

              Text("\(compact(ps.input)) · \(Int(share.rounded()))%")
                .font(.system(size: scaled(11, factor: uiScale), design: .monospaced))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: scaled(96, factor: uiScale), alignment: .trailing)
            }
          }
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private func compactKPITile(
    label: String, value: String, sub: String, valueColor: Color
  ) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label)
        .font(.system(size: scaled(11, factor: uiScale), weight: .medium))
        .foregroundStyle(AppTheme.textSecondary)
      Text(value)
        .font(.system(size: scaled(19, factor: uiScale), weight: .bold).monospacedDigit())
        .foregroundStyle(valueColor)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
      Text(sub)
        .font(.system(size: scaled(10.5, factor: uiScale)).monospacedDigit())
        .foregroundStyle(AppTheme.textTertiary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(AppTheme.surfaceSecondary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  // MARK: - Popover Tab 3: Flat Performance Section

  @ViewBuilder
  private var popoverPerfSection: some View {
    if d.todayPerf.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "speedometer")
          .font(.system(size: scaled(22, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
        Text("今日暂无计时样本")
          .font(.system(size: scaled(13.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Text("仅统计包含耗时或首 Token 字段的本地请求")
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
      }
      .frame(maxWidth: .infinity)
      .padding(24)
    } else {
      ForEach(Array(d.todayPerf.enumerated()), id: \.element.id) { idx, row in
        if idx > 0 {
          Rectangle().fill(AppTheme.borderSoft).frame(height: 1).padding(.horizontal, 14)
        }
        let brand = ProviderBrand.from(row.provider)
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            ProviderLogo(brand: brand, size: scaled(14, factor: uiScale))
            Text(row.model)
              .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold, design: .monospaced))
              .foregroundStyle(AppTheme.textPrimary)
              .lineLimit(1)
            Spacer()
            Text("n = \(row.samples)")
              .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium, design: .monospaced))
              .foregroundStyle(brand.textColor)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(brand.softColor, in: Capsule())
          }

          HStack(spacing: 6) {
            perfCell(
              title: "TTFT P50",
              value: formatDuration(row.ttftP50),
              color: (row.ttftP50 ?? 9999) < 850 ? AppTheme.greenText : AppTheme.amberText)
            perfCell(
              title: "耗时 P50 / P95",
              value: "\(formatDuration(row.durationP50)) / \(formatDuration(row.durationP95))",
              color: AppTheme.textPrimary)
            perfCell(
              title: "平均 TPS",
              value: formatTPS(row.avgTPS),
              color: brand.textColor)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
      }
    }
  }

  private func perfCell(title: String, value: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.system(size: scaled(10.5, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
      Text(value)
        .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold, design: .monospaced))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 7.5)
    .padding(.vertical, 5)
    .background(AppTheme.surfaceSecondary.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

// MARK: - Popover Local Helpers

private func popoverPlanBadge(from detail: String) -> String? {
  let parts = detail.components(separatedBy: "·").map {
    $0.trimmingCharacters(in: .whitespacesAndNewlines)
  }.filter { !$0.isEmpty }
  if parts.count >= 2 { return parts.last }
  let lower = detail.lowercased()
  if lower.contains("max") { return "Max" }
  if lower.contains("pro") { return "Pro" }
  if lower.contains("plus") { return "Plus" }
  if lower.contains("team") { return "Team" }
  if lower.contains("enterprise") { return "Enterprise" }
  if lower.contains("ultra") { return "Ultra" }
  return nil
}

private func popoverClaudeName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  if quota.id == "claude" { return "主号" }
  return "账号 \(index + 1)"
}

private func popoverAgyName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  if quota.id == "agy" { return "主号" }
  if quota.id.hasPrefix("manager-") {
    let prefix = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces)
    if let prefix, !prefix.isEmpty { return prefix }
  }
  return "账号 \(index + 1)"
}

private func popoverGeminiName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  let first = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? ""
  if !first.isEmpty {
    if first == "账号槽位 0" { return "主号" }
    if first == "账号槽位 1" { return "小号" }
    return first
  }
  return index == 0 ? "主号" : "小号 \(index)"
}
