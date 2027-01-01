import AppKit
import Charts
import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - Main Sequoia Window

struct MainView: View {
  @Environment(Dashboard.self) var d
  @State private var showCustomDates = false

  private var uiScale: CGFloat {
    CGFloat(d.prefs.uiScale.factor)
  }

  private var currentSection: SectionID {
    d.section ?? .home
  }

  private var usesAnalyticsToolbar: Bool {
    [.home, .analysis, .requests, .speed].contains(currentSection)
  }

  var body: some View {
    @Bindable var state = d
    NavigationSplitView {
      List(selection: $state.section) {
        Section {
          ForEach([SectionID.home, .quota, .timeline, .forecast, .analysis, .requests, .speed]) { item in
            Label(item.rawValue, systemImage: item.icon)
              .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textPrimary)
              .padding(.vertical, 2)
              .tag(item)
          }
        } header: {
          Text("监控与分析")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
        }
        Section {
          ForEach([SectionID.sources, .settings]) { item in
            Label(item.rawValue, systemImage: item.icon)
              .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textPrimary)
              .padding(.vertical, 2)
              .tag(item)
          }
        } header: {
          Text("系统")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
        }
      }
      .listStyle(.sidebar)
      .navigationSplitViewColumnWidth(
        min: 174,
        ideal: d.prefs.uiScale == .comfortable ? 196 : 184,
        max: 220
      )
      .safeAreaInset(edge: .bottom) {
        HStack(spacing: 7) {
          Image(systemName: d.scanning ? "arrow.triangle.2.circlepath" : "lock.shield.fill")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          Text(d.scanning ? "正在只读采集…" : "100% 本地只读")
            .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
          Spacer()
        }
        .foregroundStyle(AppTheme.greenText)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(AppTheme.greenSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(AppTheme.green.opacity(0.28), lineWidth: 0.75)
        )
        .padding(11)
      }
    } detail: {
      VStack(spacing: 0) {
        switch currentSection {
        case .home:
          OverviewWorkspace()
        case .quota:
          ScrollView {
            QuotaOverviewGrid()
              .padding(20)
          }
          .background(AppTheme.windowBackground)
        case .timeline:
          ScrollView {
            QuotaWindowWorkspace()
              .padding(20)
          }
          .background(AppTheme.windowBackground)
        case .forecast:
          ScrollView {
            QuotaForecastWorkspace()
              .padding(20)
          }
          .background(AppTheme.windowBackground)
        case .analysis:
          AnalysisWorkspace()
        case .requests:
          RequestsWorkspace()
        case .speed:
          PerformanceWorkspace()
        case .sources:
          SourcesView()
            .background(AppTheme.windowBackground)
        case .settings:
          SettingsView()
            .background(AppTheme.windowBackground)
        }

        // Bottom Status Bar
        Rectangle().fill(AppTheme.border).frame(height: 1)
        HStack(spacing: 10) {
          let health = d.dataSourceHealthCount
          HStack(spacing: 6) {
            StatusLED(
              state: !d.scanError.isEmpty || !d.errors.isEmpty
                ? .warn
                : (health.healthy > 0 ? .ok : .warn),
              size: 7)
            if !d.scanError.isEmpty {
              Text(d.scanError)
                .foregroundStyle(AppTheme.amberText)
            } else {
              Text("\(health.healthy)/\(health.total) 数据源正常 · 本地 SQLite 只读统计")
                .foregroundStyle(AppTheme.textSecondary)
            }
          }

          Spacer()

          if !d.report.errors.isEmpty || !d.errors.isEmpty {
            Button("查看数据源状态") { d.section = .sources }
              .buttonStyle(.link)
              .font(.system(size: scaled(12, factor: uiScale)))
          }

          if let last = d.lastScan ?? d.visible.map(\.time).max() {
            Text("更新于 \(last.formatted(date: .omitted, time: .standard))")
              .foregroundStyle(AppTheme.textTertiary)
              .monospacedDigit()
          }
        }
        .font(.system(size: scaled(12, factor: uiScale)))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AppTheme.toolbarBackground)
      }
      .navigationTitle(currentSection.rawValue)
      .toolbar {
        if currentSection == .home {
          ToolbarItem(placement: .navigation) {
            Button {
              withAnimation(.easeInOut(duration: 0.18)) {
                d.prefs.showQuotaRail.toggle()
              }
            } label: {
              Label(
                d.prefs.showQuotaRail ? "隐藏额度栏" : "显示额度栏",
                systemImage: "sidebar.left"
              )
            }
            .help(d.prefs.showQuotaRail ? "收起左侧常驻额度栏" : "展开左侧常驻额度栏")
          }
        }

        if usesAnalyticsToolbar {
          ToolbarItem(placement: .principal) {
            HStack(spacing: 3) {
              ForEach(TimeRange.allCases) { tr in
                let active = d.timeRange == tr
                Button {
                  d.setTimeRange(tr)
                  if tr == .custom { showCustomDates = true }
                } label: {
                  Text(tr.label)
                    .font(.system(size: scaled(12, factor: uiScale), weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                      active ? AppTheme.segmentActive : Color.clear,
                      in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .plainHitTarget(cornerRadius: 6, showHoverEffect: !active)
                }
                .buttonStyle(.plain)
              }
            }
            .padding(3)
            .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
            )
            .popover(isPresented: $showCustomDates, arrowEdge: .bottom) {
              VStack(alignment: .leading, spacing: 12) {
                Text("自定义日期范围")
                  .font(.system(size: scaled(14, factor: uiScale), weight: .semibold))
                DatePicker("起始日期", selection: $state.start, in: ...d.end, displayedComponents: .date)
                DatePicker("结束日期", selection: $state.end, in: d.start..., displayedComponents: .date)
                HStack {
                  Spacer()
                  Button("应用范围") {
                    d.setTimeRange(.custom)
                    showCustomDates = false
                  }
                  .buttonStyle(.borderedProminent)
                  .controlSize(.regular)
                }
              }
              .padding(16)
              .frame(width: 280)
              .environment(\.uiScaleFactor, uiScale)
            }
          }
        }

        ToolbarItemGroup(placement: .primaryAction) {
          // Global Currency Quick Toggle ($ USD / ¥ CNY)
          HStack(spacing: 2) {
            ForEach(DisplayCurrency.allCases) { curr in
              let active = d.prefs.displayCurrency == curr
              Button {
                d.prefs.displayCurrency = curr
                Task { await d.save() }
              } label: {
                Text(curr == .usd ? "$ USD" : "¥ CNY")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .bold : .medium).monospacedDigit())
                  .foregroundStyle(active ? Color.white : AppTheme.textSecondary)
                  .padding(.horizontal, 8.5)
                  .padding(.vertical, 4)
                  .background(
                    active ? AppTheme.accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                  .plainHitTarget(cornerRadius: 6, showHoverEffect: !active)
              }
              .buttonStyle(.plain)
            }
          }
          .padding(2.5)
          .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(AppTheme.border, lineWidth: 0.75)
          )
          .help(String(format: "全局切换费用显示币种（当前汇率 1 USD = ¥%.2f）", d.activeUsdToCnyRate))

          if d.scanning || !d.active.isEmpty {
            ProgressView()
              .controlSize(.small)
          }
          Button {
            d.refresh(manual: true)
          } label: {
            Label("刷新", systemImage: "arrow.clockwise")
          }
          .keyboardShortcut("r")
          .help("手动刷新所有数据源 (⌘R)")
        }
      }
    }
    .frame(minWidth: 1080, minHeight: 720)
    .environment(\.uiScaleFactor, uiScale)
    .preferredColorScheme(AppTheme.colorScheme(for: d.prefs.appearance))
    .onAppear { d.setMainWindowOpen(true) }
    .onDisappear { d.setMainWindowOpen(false) }
  }
}

// MARK: - Filter Bar (Shared across Overview, Analysis, Requests, Speed)

struct AnalyticsFilterBar: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale

  private let allProviderOptions: [(id: String, moduleKey: String?, label: String, brand: ProviderBrand?)] = [
    ("", nil, "全部", nil),
    ("Codex", "codex", "Codex", .codex),
    ("Claude Code", "claude", "Claude", .claude),
    ("DeepSeek", "deepseek", "DeepSeek", .deepseek),
    ("Antigravity", "agy", "Antigravity", .agy),
  ]

  private var providerOptions: [(id: String, label: String, brand: ProviderBrand?)] {
    allProviderOptions.compactMap { item in
      if let key = item.moduleKey, !d.isProviderVisible(key) { return nil }
      return (item.id, item.label, item.brand)
    }
  }

  private var showAccountSubBar: Bool {
    d.provider == "Antigravity" && d.isProviderVisible("agy")
  }

  private var hasActiveFilters: Bool {
    !d.provider.isEmpty || !d.account.isEmpty || !d.model.isEmpty || !d.hostFilter.isEmpty
  }

  private var hostOptions: [String] {
    Array(Set(d.availableHosts).union(d.prefs.remoteHosts.map(\.name))).sorted()
  }

  private var hostFilterLabel: String {
    if d.hostFilter.isEmpty { return "全部机器" }
    if d.hostFilter == Event.localHostFilter { return "仅本机" }
    return d.hostFilter
  }

  var body: some View {
    let compactBar = showAccountSubBar && !d.availableAccounts.isEmpty
    let hPadSingle: CGFloat = compactBar ? 7.5 : (uiScale > 1.05 ? 9 : 10.5)
    let hPadTwoRow: CGFloat = uiScale > 1.05 ? 9 : 10.5

    ViewThatFits(in: .horizontal) {
      HStack(spacing: compactBar ? 6.5 : (uiScale > 1.05 ? 8 : 9.5)) {
        providerCapsuleTrack(hPad: hPadSingle)
        if compactBar {
          accountSubBarTrack
        }
        Spacer(minLength: 4)
        trailingFilters(compactBar: compactBar)
      }

      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: uiScale > 1.05 ? 8 : 9.5) {
          providerCapsuleTrack(hPad: hPadTwoRow)
          Spacer(minLength: 4)
          trailingFilters(compactBar: true)
        }
        if compactBar {
          accountSubBarTrack
        }
      }
    }
  }

  private func providerCapsuleTrack(hPad: CGFloat) -> some View {
    HStack(spacing: 2.5) {
      ForEach(providerOptions, id: \.id) { opt in
        let active = d.provider == opt.id
        Button {
          d.provider = opt.id
          if opt.id != "Antigravity" {
            d.account = ""
          }
          d.applyFilters()
        } label: {
          HStack(spacing: 4) {
            if let brand = opt.brand {
              ProviderLogo(brand: brand, size: scaled(13.5, factor: uiScale), monochrome: active)
            }
            Text(opt.label)
              .font(.system(size: scaled(12, factor: uiScale), weight: active ? .semibold : .medium))
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
          .foregroundStyle(active ? Color.white : AppTheme.textSecondary)
          .padding(.horizontal, hPad)
          .padding(.vertical, 5.5)
          .background(
            active ? AppTheme.accent : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          .plainHitTarget(cornerRadius: 7, showHoverEffect: !active)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(3)
    .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9.5, style: .continuous)
        .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
    )
    .fixedSize(horizontal: true, vertical: false)
  }

  private var accountSubBarTrack: some View {
    HStack(spacing: 2) {
      accountPill(label: "全部账号", value: "")
      ForEach(d.availableAccounts.prefix(4), id: \.self) { acc in
        accountPill(label: acc, value: acc)
      }
    }
    .padding(3)
    .background(AppTheme.indigoSoft, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9.5, style: .continuous)
        .strokeBorder(AppTheme.indigo.opacity(0.28), lineWidth: 0.75)
    )
    .fixedSize(horizontal: true, vertical: false)
  }

  @ViewBuilder
  private func trailingFilters(compactBar: Bool) -> some View {
    // Machine Filter Menu (Shown automatically whenever remote machines exist)
    if !hostOptions.isEmpty || !d.hostFilter.isEmpty {
      let hostSelected = !d.hostFilter.isEmpty
      HStack(spacing: 0) {
        Menu {
          Button {
            d.setHostFilter("")
          } label: {
            HStack {
              Text("全部机器")
              if d.hostFilter.isEmpty { Image(systemName: "checkmark") }
            }
          }
          Button {
            d.setHostFilter(Event.localHostFilter)
          } label: {
            HStack {
              Text("仅本机")
              if d.hostFilter == Event.localHostFilter { Image(systemName: "checkmark") }
            }
          }
          if !hostOptions.isEmpty {
            Divider()
            ForEach(hostOptions, id: \.self) { host in
              Button {
                d.setHostFilter(host)
              } label: {
                HStack {
                  Text(host)
                  if d.hostFilter == host { Image(systemName: "checkmark") }
                }
              }
            }
          }
        } label: {
          Label(
            hostSelected ? hostFilterLabel : (compactBar ? "全部机器" : "来源机器 · 全部"),
            systemImage: hostSelected && d.hostFilter != Event.localHostFilter
              ? "server.rack" : "laptopcomputer"
          )
          .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
          .foregroundStyle(hostSelected ? Color.white : AppTheme.tealText)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.leading, 10)
          .padding(.trailing, hostSelected ? 6 : 9)
          .padding(.vertical, 5.5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()

        if hostSelected {
          Rectangle()
            .fill(Color.white.opacity(0.28))
            .frame(width: 1, height: 14)
          Button {
            d.setHostFilter("")
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: scaled(10, factor: uiScale), weight: .bold))
              .foregroundStyle(Color.white)
              .frame(width: scaled(24, factor: uiScale), height: scaled(25, factor: uiScale))
              .plainHitTarget(
                cornerRadius: 6,
                hoverFill: Color.white.opacity(0.18),
                hoverBorder: Color.clear)
          }
          .buttonStyle(.plain)
          .help("清除机器筛选")
        }
      }
      .background(
        hostSelected ? AppTheme.teal : AppTheme.tealSoft,
        in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
          .strokeBorder(
            hostSelected ? AppTheme.teal : AppTheme.teal.opacity(0.38),
            lineWidth: 1)
      )
      .fixedSize(horizontal: true, vertical: false)
    }

    // Prominent Model Filter Button (+ quick clear button when active)
    if !d.availableModels.isEmpty {
      let modelSelected = !d.model.isEmpty
      HStack(spacing: 0) {
        Menu {
          Button {
            d.model = ""
            d.applyFilters()
          } label: {
            HStack {
              Text("全部模型")
              if d.model.isEmpty { Image(systemName: "checkmark") }
            }
          }
          Divider()
          ForEach(d.availableModels, id: \.self) { m in
            Button {
              d.model = m
              d.applyFilters()
            } label: {
              HStack {
                Text(m)
                if d.model == m { Image(systemName: "checkmark") }
              }
            }
          }
        } label: {
          Label(
            modelSelected ? d.model : (compactBar ? "全部模型" : "筛选模型 · 全部"),
            systemImage: modelSelected
              ? "line.3.horizontal.decrease.circle.fill"
              : "line.3.horizontal.decrease.circle"
          )
          .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
          .foregroundStyle(modelSelected ? Color.white : AppTheme.blueText)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.leading, 10)
          .padding(.trailing, modelSelected ? 6 : 9)
          .padding(.vertical, 5.5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()

        if modelSelected {
          Rectangle()
            .fill(Color.white.opacity(0.28))
            .frame(width: 1, height: 14)
          Button {
            d.model = ""
            d.applyFilters()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: scaled(10, factor: uiScale), weight: .bold))
              .foregroundStyle(Color.white)
              .frame(width: scaled(24, factor: uiScale), height: scaled(25, factor: uiScale))
              .plainHitTarget(
                cornerRadius: 6,
                hoverFill: Color.white.opacity(0.18),
                hoverBorder: Color.clear)
          }
          .buttonStyle(.plain)
          .help("清除模型筛选")
        }
      }
      .background(
        modelSelected ? AppTheme.accent : AppTheme.blueSoft,
        in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
          .strokeBorder(
            modelSelected ? AppTheme.accent : AppTheme.accent.opacity(0.38),
            lineWidth: 1)
      )
      .fixedSize(horizontal: true, vertical: false)
    }

    if hasActiveFilters {
      Button {
        d.resetFilters()
      } label: {
        Label(compactBar ? "重置" : "重置筛选", systemImage: "xmark.circle")
          .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.textSecondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, compactBar ? 7 : 9)
          .padding(.vertical, 5.5)
          .plainHitTarget(cornerRadius: 7)
      }
      .buttonStyle(.plain)
      .help("重置全部筛选")
    }
  }

  private func accountPill(label: String, value: String) -> some View {
    let active = d.account == value
    return Button {
      d.account = value
      d.applyFilters()
    } label: {
      Text(label)
        .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .semibold : .medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(active ? Color.white : AppTheme.indigoText)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
          active ? AppTheme.indigo : Color.clear,
          in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        .plainHitTarget(
          cornerRadius: 6.5,
          hoverFill: AppTheme.indigo.opacity(0.16),
          hoverBorder: AppTheme.indigo.opacity(0.45),
          showHoverEffect: !active)
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Section 1: Overview Workspace

private struct OverviewWorkspace: View {
  @Environment(Dashboard.self) var d

  var body: some View {
    HStack(spacing: 0) {
      if d.prefs.showQuotaRail {
        CompactQuotaRail()
          .transition(.move(edge: .leading).combined(with: .opacity))
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          AnalyticsFilterBar()
          OverviewKPIStrip(summary: d.rangeSummary)
          CacheHitMissPanel(summary: d.rangeSummary)
          TrendComboChartCard(points: d.trendPoints, range: d.timeRange)
          ModelBreakdownTableCard(rows: d.modelBreakdowns)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minWidth: 0, maxWidth: .infinity)
      .clipped()
      .background(AppTheme.windowBackground)
    }
  }
}

private struct OverviewKPIStrip: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  let summary: Summary

  var body: some View {
    let columns = Array(repeating: GridItem(.flexible(), spacing: 11), count: 5)
    let costValue = formatDisplayCosts(
      summary.costs, currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)
    LazyVGrid(columns: columns, spacing: 11) {
      kpiCard(
        label: "请求次数",
        value: "\(summary.count)",
        sub: "有效计量 \(summary.measured)",
        color: AppTheme.textPrimary)
      kpiCard(
        label: "总输入",
        value: compact(summary.input),
        sub: "命中 \(compact(summary.hits))",
        color: AppTheme.blueText)
      kpiCard(
        label: "模型输出",
        value: compact(summary.output),
        sub: summary.measured > 0 ? "均 \(compact(summary.output / summary.measured))/次" : "输出 Token",
        color: AppTheme.purpleText)
      kpiCard(
        label: "缓存命中率",
        value: percent(summary.ratio),
        sub: "未命中 \(compact(summary.missed))",
        color: AppTheme.greenText)
      kpiCard(
        label: "估算费用",
        value: costValue,
        sub: summary.unpriced > 0
          ? "含 \(summary.unpriced) 条未定价"
          : "\(d.prefs.displayCurrency.label) · API 等价",
        color: AppTheme.textPrimary)
    }
  }

  private func kpiCard(label: String, value: String, sub: String, color: Color) -> some View {
    SurfaceCard(padding: 12, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: 4) {
        Text(label)
          .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.textSecondary)
          .lineLimit(1)
        Text(value)
          .font(.system(size: scaled(23, factor: uiScale), weight: .bold).monospacedDigit())
          .foregroundStyle(color)
          .lineLimit(1)
          .minimumScaleFactor(0.72)
        Text(sub)
          .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())
          .foregroundStyle(AppTheme.textTertiary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct CacheHitMissPanel: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let summary: Summary

  var body: some View {
    SurfaceCard(padding: 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("缓存命中 / 未命中")
            .font(.system(size: scaled(14.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          Spacer()
          Text("按总输入 Token 统计（分母 \(compact(summary.denominator))）")
            .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())
            .foregroundStyle(AppTheme.textTertiary)
        }
        CacheHitMissBar(hits: summary.hits, missed: summary.missed, height: 11)
      }
    }
  }
}

private struct TrendComboChartCard: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let points: [TrendPoint]
  let range: TimeRange

  private var isHourly: Bool {
    range == .hour1 || range == .hour5 || range == .day1
  }

  var body: some View {
    let chartHeight = scaled(210, factor: uiScale)
    SurfaceCard(padding: 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("输入与输出用量趋势")
            .font(.system(size: scaled(14.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          Spacer()
          HStack(spacing: 14) {
            HStack(spacing: 5) {
              RoundedRectangle(cornerRadius: 2.5).fill(AppTheme.indigo).frame(width: 10, height: 10)
              Text("总输入").foregroundStyle(AppTheme.indigoText)
            }
            HStack(spacing: 5) {
              Circle().fill(AppTheme.teal).frame(width: 9, height: 9)
              Text("模型输出").foregroundStyle(AppTheme.tealText)
            }
          }
          .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
        }

        if points.isEmpty {
          VStack(spacing: 6) {
            Image(systemName: "chart.bar.xaxis")
              .font(.system(size: scaled(24, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
            Text("所选时段暂无计量数据")
              .font(.system(size: scaled(13, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
          }
          .frame(maxWidth: .infinity)
          .frame(height: chartHeight)
        } else {
          Chart(points) { p in
            BarMark(
              x: .value("时间", p.bucket, unit: isHourly ? .hour : .day),
              y: .value("总输入", p.input),
              width: .ratio(0.54)
            )
            .foregroundStyle(
              LinearGradient(
                colors: [AppTheme.indigo, AppTheme.indigo.opacity(0.65)],
                startPoint: .top, endPoint: .bottom)
            )
            .cornerRadius(4.5)

            AreaMark(
              x: .value("时间", p.bucket, unit: isHourly ? .hour : .day),
              y: .value("模型输出", p.output)
            )
            .foregroundStyle(
              LinearGradient(
                colors: [AppTheme.teal.opacity(0.26), AppTheme.teal.opacity(0.02)],
                startPoint: .top, endPoint: .bottom)
            )
            .interpolationMethod(.catmullRom)

            LineMark(
              x: .value("时间", p.bucket, unit: isHourly ? .hour : .day),
              y: .value("模型输出", p.output)
            )
            .foregroundStyle(AppTheme.teal)
            .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.catmullRom)

            PointMark(
              x: .value("时间", p.bucket, unit: isHourly ? .hour : .day),
              y: .value("模型输出", p.output)
            )
            .foregroundStyle(AppTheme.teal)
            .symbolSize(36)
          }
          .chartYAxis {
            AxisMarks(position: .leading) { val in
              AxisGridLine(stroke: StrokeStyle(lineWidth: 0.65, dash: [3, 3]))
                .foregroundStyle(AppTheme.border)
              AxisValueLabel {
                if let n = val.as(Int.self) {
                  Text(compact(n))
                    .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                    .foregroundStyle(AppTheme.textTertiary)
                }
              }
            }
          }
          .chartXAxis {
            AxisMarks { val in
              AxisValueLabel {
                if let date = val.as(Date.self) {
                  Text(
                    isHourly
                      ? date.formatted(.dateTime.hour().minute())
                      : date.formatted(.dateTime.month(.defaultDigits).day())
                  )
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textTertiary)
                }
              }
            }
          }
          .frame(height: chartHeight)
        }
      }
    }
  }
}

private struct ModelBreakdownTableCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  let rows: [ModelBreakdown]

  var body: some View {
    let isLarge = uiScale > 1.05
    let wProvider: CGFloat = isLarge ? 114 : 104
    let wReq: CGFloat = isLarge ? 44 : 40
    let wIn: CGFloat = isLarge ? 72 : 66
    let wCached: CGFloat = isLarge ? 72 : 66
    let wMissed: CGFloat = isLarge ? 68 : 62
    let wOut: CGFloat = isLarge ? 64 : 58
    let wHit: CGFloat = isLarge ? 88 : 80
    let wCost: CGFloat = isLarge ? 78 : 72

    SurfaceCard(padding: 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("按模型统计")
            .font(.system(size: scaled(14.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          Spacer()
          Text("\(rows.count) 个模型")
            .font(.system(size: scaled(12, factor: uiScale)).monospacedDigit())
            .foregroundStyle(AppTheme.textTertiary)
        }

        if rows.isEmpty {
          Text("暂无模型聚合记录")
            .font(.system(size: scaled(13, factor: uiScale)))
            .foregroundStyle(AppTheme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 16)
        } else {
          VStack(spacing: 0) {
            // Header
            HStack(spacing: 5) {
              Text("供应商").lineLimit(1).frame(width: wProvider, alignment: .leading)
              Text("模型").lineLimit(1).frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
              Text("请求").lineLimit(1).frame(width: wReq, alignment: .trailing)
              Text("输入").lineLimit(1).frame(width: wIn, alignment: .trailing)
              Text("命中").lineLimit(1).frame(width: wCached, alignment: .trailing)
              Text("未命中").lineLimit(1).frame(width: wMissed, alignment: .trailing)
              Text("输出").lineLimit(1).frame(width: wOut, alignment: .trailing)
              Text("命中率").lineLimit(1).frame(width: wHit, alignment: .trailing)
              Text("估算费用").lineLimit(1).frame(width: wCost, alignment: .trailing)
            }
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textTertiary)
            .padding(.vertical, 7)
            .padding(.horizontal, 4)

            Rectangle().fill(AppTheme.border).frame(height: 1)

            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
              let brand = ProviderBrand.from(row.provider)
              HStack(spacing: 5) {
                HStack(spacing: 5) {
                  ProviderLogo(brand: brand, size: scaled(14.5, factor: uiScale))
                  Text(row.provider)
                    .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                }
                .frame(width: wProvider, alignment: .leading)

                Text(row.model)
                  .font(.system(size: scaled(13, factor: uiScale), weight: .medium, design: .monospaced))
                  .foregroundStyle(AppTheme.textPrimary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)

                Text("\(row.count)")
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .foregroundStyle(AppTheme.textSecondary)
                  .frame(width: wReq, alignment: .trailing)

                Text(compact(row.input))
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .foregroundStyle(AppTheme.blueText)
                  .fontWeight(.medium)
                  .frame(width: wIn, alignment: .trailing)

                Text(compact(row.cached))
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .foregroundStyle(AppTheme.greenText)
                  .frame(width: wCached, alignment: .trailing)

                Text(compact(row.missed))
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .foregroundStyle(AppTheme.amberText)
                  .frame(width: wMissed, alignment: .trailing)

                Text(compact(row.output))
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .foregroundStyle(AppTheme.purpleText)
                  .frame(width: wOut, alignment: .trailing)

                HStack(spacing: 4) {
                  if let rate = row.hitRate {
                    GeometryReader { geo in
                      ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.progressTrack)
                        Capsule()
                          .fill(rate >= 0.7 ? AppTheme.green : (rate >= 0.4 ? AppTheme.amber : AppTheme.red))
                          .frame(width: geo.size.width * min(1, max(0, rate)))
                      }
                    }
                    .frame(width: 20, height: 5)
                  }
                  Text(percent(row.hitRate))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .foregroundStyle(
                      (row.hitRate ?? 0) >= 0.7 ? AppTheme.greenText : AppTheme.textSecondary)
                }
                .frame(width: wHit, alignment: .trailing)

                Text(
                  formatDisplayCosts(
                    row.costs, currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(AppTheme.textPrimary)
                .fontWeight(.medium)
                .frame(width: wCost, alignment: .trailing)
              }
              .font(.system(size: scaled(13, factor: uiScale)).monospacedDigit())
              .padding(.vertical, 8)
              .padding(.horizontal, 4)
              .background(idx % 2 == 1 ? AppTheme.surfaceSecondary.opacity(0.45) : Color.clear)

              if idx < rows.count - 1 {
                Rectangle().fill(AppTheme.borderSoft).frame(height: 0.75)
              }
            }
          }
        }
      }
    }
  }
}

// MARK: - Section 3: Analysis Workspace (Precomputed Aggregations Only)

private struct AnalysisWorkspace: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale

  private struct ProviderRow: Identifiable {
    let id: String
    let provider: String
    let count: Int
    let input: Int
    let cached: Int
    let missed: Int
    let output: Int
    let costs: [String: Double]
    var hitRate: Double? {
      let denom = cached + missed
      return denom > 0 ? Double(cached) / Double(denom) : nil
    }
  }

  private var providerRows: [ProviderRow] {
    let grouped = Dictionary(grouping: d.modelBreakdowns, by: \.provider)
    return grouped.map { provider, items in
      var mergedCosts: [String: Double] = [:]
      for item in items {
        for (k, v) in item.costs { mergedCosts[k, default: 0] += v }
      }
      return ProviderRow(
        id: provider,
        provider: provider,
        count: items.reduce(0) { $0 + $1.count },
        input: items.reduce(0) { $0 + $1.input },
        cached: items.reduce(0) { $0 + $1.cached },
        missed: items.reduce(0) { $0 + $1.missed },
        output: items.reduce(0) { $0 + $1.output },
        costs: mergedCosts)
    }
    .sorted { $0.input > $1.input }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        AnalyticsFilterBar()
        OverviewKPIStrip(summary: d.rangeSummary)
        TrendComboChartCard(points: d.trendPoints, range: d.timeRange)

        // By Provider Card
        SurfaceCard(padding: 14, cornerRadius: 11) {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("按供应商汇总")
                .font(.system(size: scaled(14.5, factor: uiScale), weight: .semibold))
              Spacer()
              Text("\(providerRows.count) 家供应商")
                .font(.system(size: scaled(12, factor: uiScale)))
                .foregroundStyle(AppTheme.textTertiary)
            }

            if providerRows.isEmpty {
              Text("当前筛选条件下暂无数据")
                .font(.system(size: scaled(13, factor: uiScale)))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 14)
            } else {
              let totalIn = max(1, d.rangeSummary.input)
              VStack(spacing: 10) {
                ForEach(providerRows) { row in
                  let brand = ProviderBrand.from(row.provider)
                  let share = Double(row.input) / Double(totalIn) * 100.0
                  VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                      HStack(spacing: 7) {
                        ProviderLogo(brand: brand, size: scaled(15, factor: uiScale))
                        Text(row.provider)
                          .font(.system(size: scaled(13.5, factor: uiScale), weight: .semibold))
                        BadgePill(text: "\(row.count) 次", tone: .neutral)
                      }
                      Spacer()
                      HStack(spacing: 16) {
                        Text("输入 \(compact(row.input))").foregroundStyle(AppTheme.blueText)
                        Text("命中 \(percent(row.hitRate))").foregroundStyle(AppTheme.greenText)
                        Text("输出 \(compact(row.output))").foregroundStyle(AppTheme.purpleText)
                        Text(
                          formatDisplayCosts(
                            row.costs, currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)
                        )
                        .fontWeight(.semibold)
                        .foregroundStyle(AppTheme.textPrimary)
                      }
                      .font(.system(size: scaled(12.5, factor: uiScale)).monospacedDigit())
                    }
                    QuotaProgressBar(remaining: share, brand: brand, threshold: -1, height: 6)
                  }
                  .padding(.vertical, 2)
                }
              }
            }
          }
        }

        // By Model Breakdown Card
        ModelBreakdownTableCard(rows: d.modelBreakdowns)
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(AppTheme.windowBackground)
  }
}

// MARK: - Section 4: Requests Workspace (Native macOS Table + Attribution Sheet + Pagination)

private struct RequestTableRow: Identifiable {
  let event: Event
  let hitRateValue: Double
  let hitRateText: String
  let missedText: String
  let feeText: String

  var id: String { event.id }
  var time: Date { event.time }
  var input: Int { event.input }
  var duration: Int { event.duration ?? -1 }
}

private struct RequestsWorkspace: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @State private var selectedEvent: Event?
  @State private var detailEvent: Event?
  @State private var selectedRowID: String?
  @State private var tableSortOrder: [KeyPathComparator<RequestTableRow>] = [
    KeyPathComparator(\RequestTableRow.time, order: .reverse)
  ]

  private func copyToPasteboard(_ text: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(text, forType: .string)
  }

  private var rows: [RequestTableRow] {
    let prices = d.effectivePrices
    return d.requestsPage.items.map { e in
      let rate = e.input > 0 && e.cached != nil ? Double(e.cached ?? 0) / Double(e.input) : -1
      let rateText = rate >= 0 ? percent(rate) : "—"
      let missed = e.cached.map { compact(max(0, e.input - $0)) } ?? "—"
      let summary = Summary([e], prices: prices)
      let fee = formatDisplayCosts(
        summary.costs, currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)
      return RequestTableRow(
        event: e, hitRateValue: rate, hitRateText: rateText, missedText: missed, feeText: fee)
    }
  }

  private func comparator(for key: RequestSortKey, ascending: Bool) -> KeyPathComparator<RequestTableRow> {
    let order: SortOrder = ascending ? .forward : .reverse
    switch key {
    case .time: return KeyPathComparator(\RequestTableRow.time, order: order)
    case .input: return KeyPathComparator(\RequestTableRow.input, order: order)
    case .hitRate: return KeyPathComparator(\RequestTableRow.hitRateValue, order: order)
    case .duration: return KeyPathComparator(\RequestTableRow.duration, order: order)
    }
  }

  private func syncTableOrderFromDashboard() {
    let desired = [comparator(for: d.sortKey, ascending: d.sortAscending)]
    if tableSortOrder != desired {
      tableSortOrder = desired
    }
  }

  private func syncComparator(from comparator: KeyPathComparator<RequestTableRow>) {
    let targetKey: RequestSortKey
    switch comparator.keyPath {
    case \RequestTableRow.time: targetKey = .time
    case \RequestTableRow.input: targetKey = .input
    case \RequestTableRow.hitRateValue: targetKey = .hitRate
    case \RequestTableRow.duration: targetKey = .duration
    default: return
    }
    d.setSort(targetKey, ascending: comparator.order == .forward)
  }

  var body: some View {
    VStack(spacing: 0) {
      // Top Filter & Sort Hint Bar
      VStack(alignment: .leading, spacing: 10) {
        AnalyticsFilterBar()
        requestsControlBar
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(AppTheme.windowBackground)

      Rectangle().fill(AppTheme.border).frame(height: 1)

      // Native macOS Table
      if rows.isEmpty {
        ContentUnavailableView(
          "当前条件下暂无请求记录",
          systemImage: "list.bullet.rectangle",
          description: Text("请调整上方时间范围或供应商筛选条件。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.windowBackground)
      } else {
        let isLarge = uiScale > 1.05
        Table(rows, selection: $selectedRowID, sortOrder: $tableSortOrder) {
          TableColumn("时间", value: \.time) { row in
            HStack(spacing: 4) {
              Button {
                detailEvent = row.event
              } label: {
                Image(systemName: "doc.text.magnifyingglass")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.textSecondary)
                  .frame(width: scaled(20, factor: uiScale), height: scaled(20, factor: uiScale))
                  .plainHitTarget(cornerRadius: 5)
              }
              .buttonStyle(.plain)
              .help("查看请求详细信息")

              Button {
                selectedEvent = row.event
              } label: {
                Text(row.event.time.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second()))
                  .font(.system(size: scaled(12.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.blueText)
                  .lineLimit(1)
                  .padding(.vertical, 2)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .help("点击标记该会话账号归属")
            }
          }
          .width(min: isLarge ? 148 : 134, ideal: isLarge ? 154 : 142, max: 176)

          TableColumn("供应商 / 账号") { row in
            let brand = ProviderBrand.from(row.event.provider)
            HStack(spacing: 5) {
              ProviderLogo(brand: brand, size: scaled(14.5, factor: uiScale))
              Text(row.event.provider)
                .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
              Button {
                selectedEvent = row.event
              } label: {
                let accLabel = row.event.account ?? "未归属"
                BadgePill(
                  text: accLabel,
                  tone: row.event.account == nil ? .neutral : .indigo,
                  compact: true)
                  .contentShape(Capsule())
              }
              .buttonStyle(.plain)
            }
          }
          .width(min: isLarge ? 148 : 136, ideal: isLarge ? 156 : 144, max: 196)

          TableColumn("模型") { row in
            Text(row.event.model)
              .font(.system(size: scaled(13, factor: uiScale), weight: .medium, design: .monospaced))
              .foregroundStyle(AppTheme.textPrimary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          .width(min: 110, ideal: isLarge ? 132 : 140)

          TableColumn("输入", value: \.input) { row in
            Text(compact(row.event.input))
              .font(.system(size: scaled(13, factor: uiScale), weight: .medium).monospacedDigit())
              .foregroundStyle(AppTheme.blueText)
              .lineLimit(1)
              .minimumScaleFactor(0.84)
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 62 : 56, ideal: isLarge ? 68 : 62, max: 86)

          TableColumn("命中 / 未命中") { row in
            HStack(spacing: 2.5) {
              Text(row.event.cached.map(compact) ?? "—")
                .foregroundStyle(AppTheme.greenText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
              Text("/")
                .foregroundStyle(AppTheme.textTertiary)
              Text(row.missedText)
                .foregroundStyle(AppTheme.amberText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            }
            .font(.system(size: scaled(12.5, factor: uiScale)).monospacedDigit())
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 122 : 112, ideal: isLarge ? 132 : 122, max: 156)

          TableColumn("输出") { row in
            Text(compact(row.event.output))
              .font(.system(size: scaled(13, factor: uiScale)).monospacedDigit())
              .foregroundStyle(AppTheme.purpleText)
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 50 : 46, ideal: isLarge ? 54 : 50, max: 72)

          TableColumn("命中率", value: \.hitRateValue) { row in
            Text(row.hitRateText)
              .font(.system(size: scaled(13, factor: uiScale), weight: .semibold).monospacedDigit())
              .foregroundStyle(
                row.hitRateValue >= 0.7
                  ? AppTheme.greenText
                  : (row.hitRateValue >= 0.35 ? AppTheme.amberText : AppTheme.textSecondary)
              )
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 56 : 50, ideal: isLarge ? 60 : 54, max: 76)

          TableColumn("耗时", value: \.duration) { row in
            Group {
              if let dur = row.event.duration, dur > 0 {
                Text(formatDuration(Double(dur)))
                  .font(.system(size: scaled(12, factor: uiScale), design: .monospaced))
                  .foregroundStyle(dur > 10_000 ? AppTheme.amberText : AppTheme.textPrimary)
                  .padding(.horizontal, 6.5)
                  .padding(.vertical, 2)
                  .background(AppTheme.surfaceSecondary, in: Capsule())
              } else {
                Text("—")
                  .font(.system(size: scaled(13, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
              }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 60 : 54, ideal: isLarge ? 64 : 58, max: 82)

          TableColumn("来源 / 状态") { row in
            HStack(spacing: 4) {
              if let host = row.event.host, !host.isEmpty {
                BadgePill(text: host, icon: "server.rack", tone: .teal, compact: true)
              } else if let st = row.event.status {
                BadgePill(
                  text: "\(st)",
                  tone: (200..<300).contains(st) ? .green : (st == 429 ? .amber : .red),
                  compact: true)
              } else {
                BadgePill(
                  text: row.event.source == "native" ? "本机" : row.event.source,
                  icon: row.event.source == "native" ? "laptopcomputer" : nil,
                  tone: .neutral,
                  compact: true)
              }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 76 : 66, ideal: isLarge ? 88 : 78, max: 124)

          TableColumn("估算费用") { row in
            Text(row.feeText)
              .font(.system(size: scaled(13, factor: uiScale)).monospacedDigit())
              .foregroundStyle(AppTheme.textSecondary)
              .lineLimit(1)
              .minimumScaleFactor(0.84)
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
          .width(min: isLarge ? 64 : 58, ideal: isLarge ? 70 : 64, max: 90)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { items in
          if let id = items.first, let row = rows.first(where: { $0.id == id }) {
            Button {
              detailEvent = row.event
            } label: {
              Label("查看请求详情", systemImage: "doc.text.magnifyingglass")
            }
            Button {
              selectedEvent = row.event
            } label: {
              Label("标记会话账号归属", systemImage: "person.badge.key")
            }
            Divider()
            Button {
              copyToPasteboard(row.event.model)
              d.note = "已复制模型名：\(row.event.model)"
            } label: {
              Label("复制模型名", systemImage: "doc.on.doc")
            }
            if !row.event.session.isEmpty {
              Button {
                copyToPasteboard(row.event.session)
                d.note = "已复制会话 ID"
              } label: {
                Label("复制会话 ID", systemImage: "number")
              }
            }
          }
        } primaryAction: { items in
          if let id = items.first, let row = rows.first(where: { $0.id == id }) {
            detailEvent = row.event
          }
        }
        .onChange(of: tableSortOrder) { _, newOrder in
          if let first = newOrder.first {
            syncComparator(from: first)
          }
        }
        .onAppear { syncTableOrderFromDashboard() }
        .onChange(of: d.sortKey) { _, _ in syncTableOrderFromDashboard() }
        .onChange(of: d.sortAscending) { _, _ in syncTableOrderFromDashboard() }
      }

      // Bottom Pagination Footer
      Rectangle().fill(AppTheme.border).frame(height: 1)
      HStack(spacing: 14) {
        let rp = d.requestsPage
        Text("共 \(rp.totalCount) 条记录 · 第 \(rp.page + 1) / \(rp.totalPages) 页")
          .font(.system(size: scaled(12.5, factor: uiScale)).monospacedDigit())
          .foregroundStyle(AppTheme.textSecondary)

        Spacer()

        HStack(spacing: 7) {
          Button {
            d.setPage(rp.page - 1)
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "chevron.left").font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
              Text("上一页")
            }
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(AppTheme.border, lineWidth: 0.8)
            )
            .plainHitTarget(cornerRadius: 7)
          }
          .buttonStyle(.plain)
          .disabled(rp.page <= 0)
          .opacity(rp.page <= 0 ? 0.45 : 1)

          Button {
            d.setPage(rp.page + 1)
          } label: {
            HStack(spacing: 4) {
              Text("下一页")
              Image(systemName: "chevron.right").font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
            }
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(AppTheme.border, lineWidth: 0.8)
            )
            .plainHitTarget(cornerRadius: 7)
          }
          .buttonStyle(.plain)
          .disabled(rp.page + 1 >= rp.totalPages)
          .opacity(rp.page + 1 >= rp.totalPages ? 0.45 : 1)
        }

        Picker(
          "每页条数",
          selection: Binding(
            get: { d.prefs.pageSize },
            set: { d.setPageSize($0) }
          )
        ) {
          ForEach([20, 50, 100, 200], id: \.self) { size in
            Text("\(size) 条/页").tag(size)
          }
        }
        .labelsHidden()
        .frame(width: scaled(108, factor: uiScale))
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(AppTheme.surfaceSecondary)
    }
    .sheet(item: $selectedEvent) { event in
      SessionAttributionSheet(event: event)
        .environment(\.uiScaleFactor, uiScale)
    }
    .sheet(item: $detailEvent) { event in
      RequestDetailSheet(event: event)
        .environment(\.uiScaleFactor, uiScale)
    }
  }

  private var requestsControlBar: some View {
    HStack(spacing: 10) {
      BadgePill(
        text: "点详情图标 / 双击 / 右键查看完整记录 · 点时间或账号标记归属",
        icon: "doc.text.magnifyingglass", tone: .blue)
      Spacer()
      HStack(spacing: 5) {
        Text("排序:")
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
        sortPill("时间", key: .time)
        sortPill("输入", key: .input)
        sortPill("命中率", key: .hitRate)
        sortPill("耗时", key: .duration)
      }
    }
  }

  private func sortPill(_ title: String, key: RequestSortKey) -> some View {
    let active = d.sortKey == key
    return Button {
      d.setSort(key)
    } label: {
      HStack(spacing: 3.5) {
        Text(title)
        if active {
          Image(systemName: d.sortAscending ? "arrow.up" : "arrow.down")
            .font(.system(size: scaled(10, factor: uiScale), weight: .bold))
        }
      }
      .font(.system(size: scaled(12, factor: uiScale), weight: active ? .semibold : .medium))
      .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(
        active ? AppTheme.segmentActive : AppTheme.segmentTrack,
        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
          .strokeBorder(active ? AppTheme.border : Color.clear, lineWidth: 0.75)
      )
      .plainHitTarget(cornerRadius: 6.5, showHoverEffect: !active)
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Session Attribution Sheet

struct SessionAttributionSheet: View {
  @Environment(Dashboard.self) var d
  @Environment(\.dismiss) var dismiss
  @Environment(\.uiScaleFactor) private var uiScale
  let event: Event
  @State private var alias = ""
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 10) {
        ProviderLogo(brand: ProviderBrand.from(event.provider), size: scaled(19, factor: uiScale), boxed: true)
        VStack(alignment: .leading, spacing: 3) {
          Text("会话账号归属")
            .font(.system(size: scaled(16, factor: uiScale), weight: .bold))
          Text("\(event.provider) · \(event.model) · \(String(event.session.prefix(16)))")
            .font(.system(size: scaled(12, factor: uiScale), design: .monospaced))
            .foregroundStyle(AppTheme.textSecondary)
        }
      }

      Text("仅在确认整段会话使用同一账号时标注。保存后仅更新本机展示映射，绝不修改任何原始 Agent 会话日志。留空保存可撤销手动归属。")
        .font(.system(size: scaled(13, factor: uiScale)))
        .foregroundStyle(AppTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)

      WrappingHStack(spacing: 8, rowSpacing: 8) {
        ForEach(d.agyAccountAliases, id: \.self) { label in
          presetButton("设为\(label)", value: label)
        }
        presetButton("撤销归属", value: "")
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      TextField("输入本地账号别名（如 主号 / 小号 / 工作号）", text: $alias)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: scaled(13, factor: uiScale)))

      if let errorMessage {
        Text(errorMessage)
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.redText)
      }

      HStack {
        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("保存归属") {
          switch d.assignSession(event.session, provider: event.provider, account: alias) {
          case .cleared, .assigned:
            errorMessage = nil
            dismiss()
          case .rejected:
            errorMessage = "别名不能包含邮箱、凭据或控制字符（最多 64 字）"
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(event.session.isEmpty)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(width: scaled(440, factor: uiScale))
    .onAppear {
      alias = d.prefs.bindings[event.provider + "|" + event.session] ?? event.account ?? ""
      if alias.hasSuffix("（推断）") {
        alias = String(alias.dropLast(4))
      }
    }
  }

  private func presetButton(_ title: String, value: String) -> some View {
    Button(title) {
      alias = value
    }
    .buttonStyle(.bordered)
    .controlSize(.regular)
  }
}

// MARK: - Request Detail Sheet

struct RequestDetailSheet: View {
  @Environment(Dashboard.self) var d
  @Environment(\.dismiss) var dismiss
  @Environment(\.uiScaleFactor) private var uiScale
  let event: Event

  @State private var editingAccount = false
  @State private var aliasInput = ""
  @State private var localAccount: String?
  @State private var attributionError: String?
  @State private var copiedHint = ""

  private var brand: ProviderBrand { ProviderBrand.from(event.provider) }

  private var currentAccountLabel: String {
    if let acc = localAccount, !acc.isEmpty { return acc }
    let key = event.provider + "|" + event.session
    if !event.session.isEmpty, let bound = d.prefs.bindings[key], !bound.isEmpty {
      return bound
    }
    if let acc = event.account, !acc.isEmpty { return acc }
    return "未归属"
  }

  private var plainInputTokens: Int {
    let cached = event.cached ?? 0
    let write = event.write ?? 0
    return max(0, event.input - cached - write)
  }

  private var hitRatio: Double? {
    guard event.input > 0, let cached = event.cached else { return nil }
    return Double(cached) / Double(event.input)
  }

  private var computedTPS: Double? {
    guard let dur = event.duration, dur > 0, event.output > 0 else { return nil }
    let streamMs = max(1, dur - (event.first ?? 0))
    return Double(event.output) / (Double(streamMs) / 1000.0)
  }

  private var matchedPrice: Price? {
    let exactRates = d.effectivePrices.sorted { $0.date > $1.date }
    return exactRates.first(where: { $0.model == event.model && $0.date <= event.time })
      ?? exactRates.first(where: { $0.matches(model: event.model) && $0.date <= event.time })
  }

  private func copyText(_ value: String, label: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(value, forType: .string)
    copiedHint = "已复制\(label)"
    Task {
      try? await Task.sleep(for: .seconds(1.8))
      if copiedHint == "已复制\(label)" { copiedHint = "" }
    }
  }

  private func formatSingleFee(_ amount: Double, sourceCurrency: String) -> String {
    formatDisplayCosts(
      [sourceCurrency: amount], currency: d.prefs.displayCurrency, rate: d.activeUsdToCnyRate)
  }

  private func applyQuickAttribution(_ label: String) {
    guard !event.session.isEmpty else { return }
    switch d.assignSession(event.session, provider: event.provider, account: label) {
    case .cleared:
      localAccount = nil
      attributionError = nil
      editingAccount = false
    case .assigned(let safe):
      localAccount = safe
      attributionError = nil
      editingAccount = false
    case .rejected:
      attributionError = "别名不能包含邮箱、凭据或控制字符（最多 64 字）"
    }
  }

  var body: some View {
    let preciseTimeFormatter: DateFormatter = {
      let f = DateFormatter()
      f.dateFormat = "yyyy-MM-dd HH:mm:ss"
      return f
    }()

    VStack(spacing: 0) {
      // Header
      HStack(spacing: 10) {
        ProviderLogo(brand: brand, size: scaled(22, factor: uiScale), boxed: true)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 7) {
            Text("请求详细信息")
              .font(.system(size: scaled(16, factor: uiScale), weight: .bold))
              .foregroundStyle(AppTheme.textPrimary)
            if let st = event.status {
              BadgePill(
                text: "HTTP \(st)",
                tone: (200..<300).contains(st) ? .green : (st == 429 ? .amber : .red),
                compact: true)
            }
            BadgePill(text: event.source, tone: .neutral, compact: true)
          }
          Text("\(event.provider) · \(event.model)")
            .font(.system(size: scaled(12.5, factor: uiScale), design: .monospaced))
            .foregroundStyle(AppTheme.textSecondary)
            .lineLimit(1)
        }
        Spacer()
        if !copiedHint.isEmpty {
          BadgePill(text: copiedHint, icon: "checkmark", tone: .green, compact: true)
        }
      }
      .padding(.horizontal, 20)
      .padding(.top, 18)
      .padding(.bottom, 12)

      Rectangle().fill(AppTheme.border).frame(height: 1)

      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          // 1. Metadata + Inline Account Attribution
          SurfaceCard(padding: 13, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 8) {
              if !event.session.isEmpty {
                let aliases = d.agyAccountAliases
                ViewThatFits(in: .horizontal) {
                  HStack(spacing: 8) {
                    Text("基础元数据")
                      .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                      .foregroundStyle(AppTheme.textPrimary)
                      .lineLimit(1)
                      .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                      ForEach(aliases, id: \.self) { label in
                        Button("设为\(label)") { applyQuickAttribution(label) }
                          .buttonStyle(.bordered)
                          .controlSize(.mini)
                          .fixedSize()
                      }
                      editAttributionButton
                    }
                  }
                  VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                      Text("基础元数据")
                        .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                        .lineLimit(1)
                      Spacer(minLength: 8)
                      editAttributionButton
                    }
                    WrappingHStack(spacing: 5, rowSpacing: 5) {
                      ForEach(aliases, id: \.self) { label in
                        Button("设为\(label)") { applyQuickAttribution(label) }
                          .buttonStyle(.bordered)
                          .controlSize(.mini)
                          .fixedSize()
                      }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                  }
                }
              } else {
                Text("基础元数据")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
              }

              if editingAccount {
                VStack(alignment: .leading, spacing: 5) {
                  HStack(spacing: 8) {
                    TextField("输入账号别名（留空撤销归属）", text: $aliasInput)
                      .textFieldStyle(.roundedBorder)
                      .font(.system(size: scaled(12.5, factor: uiScale)))
                    Button("保存") {
                      applyQuickAttribution(aliasInput)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                  }
                  if let attributionError {
                    Text(attributionError)
                      .font(.system(size: scaled(11.5, factor: uiScale)))
                      .foregroundStyle(AppTheme.redText)
                  }
                }
                .padding(.vertical, 2)
              }

              metaRow("请求 ID", value: event.id, mono: true, copyLabel: "请求 ID")
              metaRow("精确时间", value: preciseTimeFormatter.string(from: event.time), mono: true)
              metaRow("供应商", value: event.provider)
              metaRow("模型名称", value: event.model, mono: true, copyLabel: "模型名")
              metaRow(
                "会话 ID",
                value: event.session.isEmpty ? "—" : event.session,
                mono: true,
                copyLabel: event.session.isEmpty ? nil : "会话 ID")
              metaRow("账号归属", value: currentAccountLabel, highlight: currentAccountLabel != "未归属")
              metaRow("来源机器", value: event.host ?? "本机", highlight: !(event.host ?? "").isEmpty)
              metaRow("HTTP 状态", value: event.status.map { "\($0)" } ?? "—", mono: true)
              metaRow("数据来源", value: event.source, mono: true, showDivider: false)
            }
          }

          // 2. Token Breakdown & Cache Hit Rate
          SurfaceCard(padding: 13, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 9) {
              HStack {
                Text("Token 构成与缓存")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Text("总输入 \(compact(event.input)) · 命中率 \(percent(hitRatio))")
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.greenText)
              }

              let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
              LazyVGrid(columns: cols, spacing: 8) {
                detailStatTile("未缓存输入", value: "\(plainInputTokens.formatted())", color: AppTheme.amberText)
                detailStatTile(
                  "缓存读取",
                  value: event.cached.map { $0.formatted() } ?? "—",
                  color: AppTheme.greenText)
                detailStatTile(
                  "缓存写入",
                  value: event.write.map { $0.formatted() } ?? "—",
                  color: AppTheme.tealText)
                detailStatTile("模型输出", value: "\(event.output.formatted())", color: AppTheme.purpleText)
                detailStatTile(
                  "推理 Token",
                  value: event.reasoning.map { $0.formatted() } ?? "—",
                  color: AppTheme.indigoText)
                detailStatTile("缓存命中率", value: percent(hitRatio), color: AppTheme.blueText)
              }

              if let cached = event.cached {
                CacheHitMissBar(hits: cached, missed: max(0, event.input - cached), height: 8)
              }
            }
          }

          // 3. Performance Metrics
          SurfaceCard(padding: 13, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 9) {
              Text("响应性能")
                .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
              HStack(spacing: 8) {
                detailStatTile(
                  "TTFT 首字延迟",
                  value: event.first.map { formatDuration(Double($0)) } ?? "—",
                  color: (event.first ?? 9999) < 850 ? AppTheme.greenText : AppTheme.amberText)
                detailStatTile(
                  "总耗时",
                  value: event.duration.map { formatDuration(Double($0)) } ?? "—",
                  color: AppTheme.textPrimary)
                detailStatTile(
                  "生成速度 TPS",
                  value: computedTPS.map { "\(formatTPS($0)) tok/s" } ?? "—",
                  color: brand.textColor)
              }
            }
          }

          // 4. Cost Breakdown in Current Display Currency
          SurfaceCard(padding: 13, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text("估算费用明细（\(d.prefs.displayCurrency.label)）")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Text(String(format: "1 USD = ¥%.2f", d.activeUsdToCnyRate))
                  .font(.system(size: scaled(11, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textTertiary)
              }

              if let price = matchedPrice, let totalAmount = price.amount(event) {
                let cached = event.cached ?? 0
                let write = event.write ?? 0
                let plain = max(0, event.input - cached - write)
                let plainFee = Double(plain) * price.input / 1_000_000
                let readFee = Double(cached) * price.read / 1_000_000
                let writeFee = Double(write) * price.write / 1_000_000
                let outFee = Double(event.output) * price.output / 1_000_000

                Text("匹配价目：\(price.model)（\(price.currency) / 1M tok）")
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textTertiary)

                metaRow("未缓存输入费用", value: formatSingleFee(plainFee, sourceCurrency: price.currency), mono: true)
                metaRow("缓存读取费用", value: formatSingleFee(readFee, sourceCurrency: price.currency), mono: true)
                if write > 0 || price.write > 0 {
                  metaRow("缓存写入费用", value: formatSingleFee(writeFee, sourceCurrency: price.currency), mono: true)
                }
                metaRow("模型输出费用", value: formatSingleFee(outFee, sourceCurrency: price.currency), mono: true)
                metaRow(
                  "合计估算费用",
                  value: formatSingleFee(totalAmount, sourceCurrency: price.currency),
                  mono: true, highlight: true, showDivider: false)
              } else if let recordedCost = event.cost, let recordedCurrency = event.currency {
                metaRow(
                  "记录费用（原币种 \(recordedCurrency)）",
                  value: formatSingleFee(recordedCost, sourceCurrency: recordedCurrency),
                  mono: true, highlight: true, showDivider: false)
              } else {
                Text("未匹配到模型单价（或缺少缓存细分字段）。可在「设置 → 公开模型价格表」中为该模型添加覆写价格。")
                  .font(.system(size: scaled(12, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
              }
            }
          }
        }
        .padding(18)
      }
      .background(AppTheme.windowBackground)

      Rectangle().fill(AppTheme.border).frame(height: 1)

      // Footer Actions
      HStack(spacing: 10) {
        Button {
          copyText(event.model, label: "模型名")
        } label: {
          Label("复制模型名", systemImage: "doc.on.doc")
        }
        .buttonStyle(.bordered)

        if !event.session.isEmpty {
          Button {
            copyText(event.session, label: "会话 ID")
          } label: {
            Label("复制会话 ID", systemImage: "number")
          }
          .buttonStyle(.bordered)
        }

        Spacer()

        Button("关闭") { dismiss() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .background(AppTheme.toolbarBackground)
    }
    .frame(width: scaled(560, factor: uiScale), height: scaled(620, factor: uiScale))
  }

  private var editAttributionButton: some View {
    Button(editingAccount ? "取消" : "修改归属") {
      editingAccount.toggle()
      attributionError = nil
      if editingAccount {
        let raw = currentAccountLabel
        aliasInput = raw == "未归属" ? "" : raw.replacingOccurrences(of: "（推断）", with: "")
      }
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.mini)
    .fixedSize()
  }

  private func metaRow(
    _ label: String, value: String, mono: Bool = false, copyLabel: String? = nil,
    highlight: Bool = false, showDivider: Bool = true
  ) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(label)
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
          .frame(width: scaled(104, factor: uiScale), alignment: .leading)
        Text(value)
          .font(
            mono
              ? .system(size: scaled(12.5, factor: uiScale), weight: highlight ? .bold : .medium, design: .monospaced)
              : .system(size: scaled(12.5, factor: uiScale), weight: highlight ? .bold : .medium)
          )
          .foregroundStyle(highlight ? AppTheme.accent : AppTheme.textPrimary)
          .textSelection(.enabled)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if let copyLabel {
          Button {
            copyText(value, label: copyLabel)
          } label: {
            Image(systemName: "doc.on.doc")
              .font(.system(size: scaled(11, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
              .padding(4)
              .plainHitTarget(cornerRadius: 5)
          }
          .buttonStyle(.plain)
          .help("复制\(copyLabel)")
        }
      }
      .padding(.vertical, 4.5)
      if showDivider {
        Rectangle().fill(AppTheme.borderSoft).frame(height: 0.75)
      }
    }
  }

  private func detailStatTile(_ title: String, value: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(.system(size: scaled(11, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
      Text(value)
        .font(.system(size: scaled(14, factor: uiScale), weight: .bold, design: .monospaced))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(AppTheme.surfaceSecondary.opacity(0.65), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
  }
}

// MARK: - Section 5: Performance Workspace (Consumes d.performanceRows)

private struct PerformanceWorkspace: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale

  private var totalSamples: Int {
    d.performanceRows.reduce(0) { $0 + $1.samples }
  }

  private var weightedTTFT: Double? {
    let valid = d.performanceRows.compactMap { r -> (Double, Int)? in
      guard let v = r.ttftP50 else { return nil }
      return (v, r.samples)
    }
    let w = valid.reduce(0) { $0 + $1.1 }
    guard w > 0 else { return nil }
    return valid.reduce(0.0) { $0 + $1.0 * Double($1.1) } / Double(w)
  }

  private var weightedP50: Double? {
    let valid = d.performanceRows.compactMap { r -> (Double, Int)? in
      guard let v = r.durationP50 else { return nil }
      return (v, r.samples)
    }
    let w = valid.reduce(0) { $0 + $1.1 }
    guard w > 0 else { return nil }
    return valid.reduce(0.0) { $0 + $1.0 * Double($1.1) } / Double(w)
  }

  private var weightedP95: Double? {
    let valid = d.performanceRows.compactMap { r -> (Double, Int)? in
      guard let v = r.durationP95 else { return nil }
      return (v, r.samples)
    }
    let w = valid.reduce(0) { $0 + $1.1 }
    guard w > 0 else { return nil }
    return valid.reduce(0.0) { $0 + $1.0 * Double($1.1) } / Double(w)
  }

  private var weightedTPS: Double? {
    let valid = d.performanceRows.compactMap { r -> (Double, Int)? in
      guard let v = r.avgTPS else { return nil }
      return (v, r.samples)
    }
    let w = valid.reduce(0) { $0 + $1.1 }
    guard w > 0 else { return nil }
    return valid.reduce(0.0) { $0 + $1.0 * Double($1.1) } / Double(w)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        AnalyticsFilterBar()

        // Transparent Telemetry Capability Notice
        HStack(spacing: 9) {
          Image(systemName: "info.circle.fill")
            .font(.system(size: scaled(13.5, factor: uiScale)))
            .foregroundStyle(AppTheme.blueText)
          Text(
            "Codex / Claude Code / DeepSeek 原生 JSONL 日志不包含耗时与首字延迟，仅 Antigravity 原生记录完整性能指标；开启 OpenCodex 补充后可补齐总耗时。"
          )
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9.5)
        .background(AppTheme.blueSoft, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 9.5, style: .continuous)
            .strokeBorder(AppTheme.accent.opacity(0.24), lineWidth: 0.8)
        )

        // Top 4 Aggregate Performance KPIs
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
          perfStatCard(
            title: "TTFT P50",
            value: formatDuration(weightedTTFT),
            sub: "首 Token 响应中位数",
            color: AppTheme.greenText)
          perfStatCard(
            title: "总耗时 P50 / P95",
            value: "\(formatDuration(weightedP50)) / \(formatDuration(weightedP95))",
            sub: "端到端完成耗时",
            color: AppTheme.textPrimary)
          perfStatCard(
            title: "平均输出速度",
            value: weightedTPS.map { "\(formatTPS($0)) tok/s" } ?? "—",
            sub: "加权平均 TPS",
            color: AppTheme.tealText)
          perfStatCard(
            title: "有效计时样本",
            value: "\(totalSamples) / \(d.rangeSummary.count)",
            sub: d.rangeSummary.count > 0
              ? "\(percent(Double(totalSamples) / Double(d.rangeSummary.count))) 含耗时字段"
              : "等待计时记录",
            color: AppTheme.indigoText)
        }

        // Per-Model Detail Table
        SurfaceCard(padding: 14, cornerRadius: 11) {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("按模型响应性能明细")
                .font(.system(size: scaled(14.5, factor: uiScale), weight: .semibold))
              Spacer()
              Text("\(d.performanceRows.count) 个模型")
                .font(.system(size: scaled(12, factor: uiScale)))
                .foregroundStyle(AppTheme.textTertiary)
            }

            if d.performanceRows.isEmpty {
              ContentUnavailableView(
                "暂无计时性能数据",
                systemImage: "speedometer",
                description: Text("只统计包含耗时或首 Token 字段的本地请求。")
              )
              .frame(maxWidth: .infinity)
              .padding(.vertical, 22)
            } else {
              let wProv = scaled(126, factor: uiScale)
              let wSamples = scaled(76, factor: uiScale)
              let wMetric = scaled(92, factor: uiScale)
              let wTPS = scaled(102, factor: uiScale)

              VStack(spacing: 0) {
                HStack(spacing: 8) {
                  Text("供应商").frame(width: wProv, alignment: .leading)
                  Text("模型").frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                  Text("样本量").frame(width: wSamples, alignment: .trailing)
                  Text("TTFT P50").frame(width: wMetric, alignment: .trailing)
                  Text("耗时 P50").frame(width: wMetric, alignment: .trailing)
                  Text("耗时 P95").frame(width: wMetric, alignment: .trailing)
                  Text("平均 TPS").frame(width: wTPS, alignment: .trailing)
                }
                .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .padding(.vertical, 7)
                .padding(.horizontal, 8)

                Rectangle().fill(AppTheme.border).frame(height: 1)

                ForEach(Array(d.performanceRows.enumerated()), id: \.element.id) { idx, row in
                  let brand = ProviderBrand.from(row.provider)
                  HStack(spacing: 8) {
                    HStack(spacing: 6) {
                      ProviderLogo(brand: brand, size: scaled(15, factor: uiScale))
                      Text(row.provider)
                        .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
                    }
                    .frame(width: wProv, alignment: .leading)

                    Text(row.model)
                      .font(.system(size: scaled(13, factor: uiScale), weight: .semibold, design: .monospaced))
                      .lineLimit(1)
                      .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                    Text("\(row.samples)")
                      .foregroundStyle(AppTheme.textSecondary)
                      .frame(width: wSamples, alignment: .trailing)

                    Text(formatDuration(row.ttftP50))
                      .foregroundStyle((row.ttftP50 ?? 9999) < 850 ? AppTheme.greenText : AppTheme.amberText)
                      .frame(width: wMetric, alignment: .trailing)

                    Text(formatDuration(row.durationP50))
                      .foregroundStyle(AppTheme.textPrimary)
                      .frame(width: wMetric, alignment: .trailing)

                    Text(formatDuration(row.durationP95))
                      .foregroundStyle(AppTheme.textSecondary)
                      .frame(width: wMetric, alignment: .trailing)

                    Text(row.avgTPS.map { "\(formatTPS($0)) tok/s" } ?? "—")
                      .foregroundStyle(brand.textColor)
                      .fontWeight(.semibold)
                      .frame(width: wTPS, alignment: .trailing)
                  }
                  .font(.system(size: scaled(13, factor: uiScale)).monospacedDigit())
                  .padding(.vertical, 8.5)
                  .padding(.horizontal, 8)
                  .background(idx % 2 == 1 ? AppTheme.surfaceSecondary.opacity(0.45) : Color.clear)

                  if idx < d.performanceRows.count - 1 {
                    Rectangle().fill(AppTheme.borderSoft).frame(height: 0.75)
                  }
                }
              }
            }
          }
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(AppTheme.windowBackground)
  }

  private func perfStatCard(title: String, value: String, sub: String, color: Color) -> some View {
    SurfaceCard(padding: 12, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.textSecondary)
        Text(value)
          .font(.system(size: scaled(21, factor: uiScale), weight: .bold, design: .monospaced))
          .foregroundStyle(color)
          .lineLimit(1)
          .minimumScaleFactor(0.75)
        Text(sub)
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
