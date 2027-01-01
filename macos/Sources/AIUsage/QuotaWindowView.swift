import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - Shared Helpers & Formatters

private let timelineScales: [QuotaWindowScale] = [.weekly, .fiveHour]

@MainActor
private enum TimelineFormatters {
  static let monthDay: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "MM/dd"
    return f
  }()

  static let monthDayCompact: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M/d"
    return f
  }()

  static let dayOnly: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "d"
    return f
  }()

  static let weekdayShort: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "EEE"
    return f
  }()

  static let weekdaySingle: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "EEEEE"
    return f
  }()

  static let hourMinute: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "HH:mm"
    return f
  }()

  static let monthDayTime: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "MM/dd HH:mm"
    return f
  }()

  static let fullDateTime: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M/d EEE HH:mm"
    return f
  }()
}

private func timelineOptionalText(_ value: String?) -> String? {
  guard let value else { return nil }
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
  return trimmed.isEmpty ? nil : trimmed
}

private func formatHoursUntilReset(_ hours: Double) -> String {
  if !hours.isFinite || hours <= 0 { return "即将" }
  if hours < 1 {
    let mins = max(1, Int((hours * 60.0).rounded()))
    return "\(mins)m"
  }
  if hours < 48 {
    return "\(Int(hours.rounded()))h"
  }
  let totalHours = Int(hours.rounded())
  let days = totalHours / 24
  let remHours = totalHours % 24
  return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
}

@MainActor
private func formatResetCompact(_ date: Date, scale: QuotaWindowScale) -> String {
  switch scale {
  case .weekly:
    return TimelineFormatters.monthDayTime.string(from: date)
  case .fiveHour:
    return TimelineFormatters.hourMinute.string(from: date)
  }
}

@MainActor
private func formatRangeSubtitle(timeline: QuotaWindowTimeline, pageOffset: Int) -> String {
  let offsetLabel: String = {
    if pageOffset == 0 { return "当前" }
    let unit: String = {
      switch timeline.span {
      case .oneWeek, .twoWeeks, .threeWeeks, .fourWeeks: return "周"
      case .twelveHours: return "×6h"
      case .oneDay, .twoDays, .threeDays: return "天"
      }
    }()
    return pageOffset > 0 ? "+\(pageOffset)\(unit)" : "\(pageOffset)\(unit)"
  }()

  let cal = Calendar.current
  switch timeline.span {
  case .twelveHours:
    let startStr = TimelineFormatters.hourMinute.string(from: timeline.axisStart)
    let endStr = TimelineFormatters.hourMinute.string(from: timeline.axisEnd)
    return "\(startStr) – \(endStr) · \(timeline.span.shortRangeLabel) · \(offsetLabel)"
  default:
    let startStr = TimelineFormatters.monthDay.string(from: timeline.axisStart)
    let inclusiveEnd = cal.date(byAdding: .second, value: -1, to: timeline.axisEnd) ?? timeline.axisEnd
    let endStr = TimelineFormatters.monthDay.string(from: inclusiveEnd)
    let range = startStr == endStr ? startStr : "\(startStr) – \(endStr)"
    return "\(range) · \(timeline.span.shortRangeLabel) · \(offsetLabel)"
  }
}

private struct BarVisualStyle {
  let trackFill: Color
  let borderColor: Color
  let fillGradient: LinearGradient
  let accentColor: Color
  let textColor: Color
  let isWarning: Bool
}

private func resolveBarVisualStyle(
  remaining: Double, brand: ProviderBrand, threshold: Double
) -> BarVisualStyle {
  let clamped = min(100, max(0, remaining))
  if threshold >= 0 && clamped <= max(5, threshold * 0.5) {
    return BarVisualStyle(
      trackFill: AppTheme.redSoft,
      borderColor: AppTheme.red.opacity(0.50),
      fillGradient: LinearGradient(
        colors: [Color(red: 0.86, green: 0.15, blue: 0.15), Color(red: 0.97, green: 0.44, blue: 0.44)],
        startPoint: .leading, endPoint: .trailing),
      accentColor: AppTheme.red,
      textColor: AppTheme.redText,
      isWarning: true
    )
  }
  if threshold >= 0 && clamped <= threshold {
    return BarVisualStyle(
      trackFill: AppTheme.amberSoft,
      borderColor: AppTheme.amber.opacity(0.50),
      fillGradient: LinearGradient(
        colors: [Color(red: 0.85, green: 0.47, blue: 0.02), Color(red: 0.98, green: 0.75, blue: 0.14)],
        startPoint: .leading, endPoint: .trailing),
      accentColor: AppTheme.amber,
      textColor: AppTheme.amberText,
      isWarning: true
    )
  }
  return BarVisualStyle(
    trackFill: brand.softColor,
    borderColor: brand.accentColor.opacity(0.46),
    fillGradient: brand.barGradient,
    accentColor: brand.accentColor,
    textColor: brand.textColor,
    isWarning: false
  )
}

@MainActor
private func rowTooltipText(
  _ row: QuotaWindowRow, now: Date, showUsed: Bool
) -> String {
  var lines: [String] = []
  var header = row.title
  if let sub = row.subtitle, !sub.isEmpty {
    header += " · \(sub)"
  }
  if let tag = row.sourceTag, !tag.isEmpty {
    header += " [\(tag)]"
  }
  lines.append(header)

  let rem = Int(min(100, max(0, row.remaining)).rounded())
  let used = 100 - rem
  switch row.state {
  case .active:
    lines.append(showUsed ? "当前已用：\(used)%（剩余 \(rem)%）" : "当前剩余：\(rem)%（已用 \(used)%）")
    if let start = row.windowStart, let reset = row.resetAt {
      lines.append(
        "本周期：\(TimelineFormatters.fullDateTime.string(from: start)) → \(TimelineFormatters.fullDateTime.string(from: reset))"
      )
      lines.append("重置倒计时：\(countdown(reset, now: now))")
    } else if let reset = row.resetAt {
      lines.append("重置时间：\(TimelineFormatters.fullDateTime.string(from: reset))（\(countdown(reset, now: now))）")
    }
    if let next = row.nextResetAt {
      lines.append("下一周期重置：\(TimelineFormatters.fullDateTime.string(from: next))")
    }
  case .idleFull:
    lines.append("状态：满额可用（100%）· 首次使用后启动计时周期")
  case .unknownReset:
    lines.append(showUsed ? "状态：已用 \(used)% · 官方未返回重置时间" : "状态：剩余 \(rem)% · 官方未返回重置时间")
  case .expiredPendingRefresh:
    lines.append("状态：当前周期已过 · 请刷新获取新周期数据")
  }

  if let rate = row.burnRatePerHour, rate >= 0.1 {
    let rateStr = rate >= 10 ? "~\(Int(rate.rounded()))%/h" : String(format: "~%.1f%%/h", rate)
    if let dep = row.estimatedDepletion {
      lines.append("消耗速率：\(rateStr) · 预计 \(TimelineFormatters.fullDateTime.string(from: dep)) 耗尽")
    } else {
      lines.append("消耗速率：\(rateStr)")
    }
  }

  if !row.companionBadges.isEmpty {
    let comp = row.companionBadges
      .map { "\($0.label) \(Int(min(100, max(0, $0.remaining)).rounded()))%" }
      .joined(separator: " / ")
    lines.append("关联窗口：\(comp)")
  }

  if row.isStale {
    lines.append("提示：该快照观测于 \(TimelineFormatters.hourMinute.string(from: row.observedAt))，可能已过期")
  }
  if row.providerKey == "gemini" {
    lines.append("点击查看额度预测趋势（网页端无本地请求日志）")
  } else {
    lines.append("点击跳转该账号的请求记录")
  }
  return lines.joined(separator: "\n")
}

private struct AxisColumnSegment: Identifiable {
  let id: Int
  let date: Date
  let startFraction: Double
  let endFraction: Double
  let isDayStart: Bool
}

private func buildAxisColumns(for timeline: QuotaWindowTimeline) -> [AxisColumnSegment] {
  let cal = Calendar.current
  let ticks = timeline.tickDates.filter { $0 < timeline.axisEnd }
  guard !ticks.isEmpty else { return [] }
  return ticks.enumerated().compactMap { idx, date in
    let f0 = max(0, min(1, timeline.fraction(for: date)))
    let f1: Double = {
      if idx + 1 < ticks.count {
        return max(0, min(1, timeline.fraction(for: ticks[idx + 1])))
      }
      return 1.0
    }()
    guard f1 > f0 + 0.0005 else { return nil }
    let hour = cal.component(.hour, from: date)
    let isDayStart = timeline.scale == .weekly || hour == 0
    return AxisColumnSegment(
      id: idx, date: date, startFraction: f0, endFraction: f1, isDayStart: isDayStart)
  }
}

private func compactPopoverTitle(for row: QuotaWindowRow) -> String {
  var t = row.title
  t = t.replacingOccurrences(of: "Antigravity", with: "AGY")
  t = t.replacingOccurrences(of: "Claude Code", with: "Claude")
  t = t.replacingOccurrences(of: "Gemini Web", with: "Gemini")
  t = t.replacingOccurrences(of: "Gemini 网页", with: "Gemini")
  return t
}

// MARK: - 1. Main Window Workspace (`SectionID.timeline`)

struct QuotaWindowWorkspace: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @Environment(\.colorScheme) private var colorScheme
  @State private var scale: QuotaWindowScale
  @State private var pageOffset: Int = 0
  @State private var hoveredRowId: String? = nil
  @State private var showRowFilterPopover: Bool = false

  init(initialScale: QuotaWindowScale = .weekly) {
    _scale = State(initialValue: initialScale)
  }

  private var leftColumnWidth: CGFloat {
    d.prefs.uiScale == .comfortable ? 232 : 210
  }

  private var headerHeight: CGFloat {
    scaled(54, factor: uiScale)
  }

  private var rowHeight: CGFloat {
    scaled(58, factor: uiScale)
  }

  private var currentSpan: QuotaWindowSpan {
    scale == .weekly ? d.prefs.timelineWeeklySpan : d.prefs.timelineFiveHourSpan
  }

  private var spanOptions: [QuotaWindowSpan] {
    QuotaWindowSpan.options(for: scale)
  }

  private var spanIndexBinding: Binding<Double> {
    Binding(
      get: {
        Double(spanOptions.firstIndex(of: currentSpan) ?? (scale == .weekly ? 1 : 3))
      },
      set: { newValue in
        let idx = min(max(0, Int(newValue.rounded())), spanOptions.count - 1)
        setSpan(spanOptions[idx])
      }
    )
  }

  private func setSpan(_ span: QuotaWindowSpan) {
    if scale == .weekly {
      d.prefs.timelineWeeklySpan = span
    } else {
      d.prefs.timelineFiveHourSpan = span
    }
  }

  private func stepSpan(by delta: Int) {
    let options = spanOptions
    let idx = options.firstIndex(of: currentSpan) ?? 0
    let next = min(max(0, idx + delta), options.count - 1)
    setSpan(options[next])
  }

  var body: some View {
    let timeline = QuotaWindowTimelineBuilder.build(
      quotas: d.visible,
      scale: scale,
      span: currentSpan,
      pageOffset: pageOffset,
      hiddenRowIds: d.prefs.hiddenTimelineRowIds,
      hideAgyClaudePool: d.prefs.hideTimelineAgyClaudePool,
      now: d.now
    )
    let nowFraction = timeline.fraction(for: timeline.now)
    let showNowLine = nowFraction >= 0 && nowFraction <= 1

    VStack(alignment: .leading, spacing: 14) {
      // Top Control Header
      workspaceHeader(timeline: timeline)

      // Optional Staggered Recommendation Strip
      if let rec = timeline.recommendation {
        recommendationBanner(rec, timeline: timeline)
      }

      // Main Gantt Calendar Board
      if timeline.allRows.isEmpty {
        SurfaceCard(padding: 32, cornerRadius: 12) {
          VStack(spacing: 12) {
            ContentUnavailableView(
              "暂无周期型额度窗口",
              systemImage: "calendar.day.timeline.left",
              description: Text("当前未检测到启用中的 7 天或 5 小时周期额度。请前往「设置」开启供应商板块展示，或点击刷新获取最新额度。")
            )
            HStack(spacing: 10) {
              Button("打开设置") { d.section = .settings }
                .buttonStyle(.borderedProminent)
              Button("立即刷新") { d.refresh(manual: true) }
                .buttonStyle(.bordered)
                .disabled(!d.active.isEmpty)
            }
          }
          .frame(maxWidth: .infinity)
        }
      } else if timeline.rows.isEmpty {
        SurfaceCard(padding: 28, cornerRadius: 12) {
          VStack(spacing: 12) {
            ContentUnavailableView(
              "所有额度窗口行已隐藏",
              systemImage: "eye.slash",
              description: Text("已通过上方「显示项」隐藏了全部 \(timeline.allRows.count) 条额度窗口。")
            )
            Button("恢复全部显示") {
              d.resetTimelineRowFilters()
            }
            .buttonStyle(.borderedProminent)
          }
          .frame(maxWidth: .infinity)
        }
      } else {
        SurfaceCard(padding: 0, cornerRadius: 12) {
          VStack(spacing: 0) {
            // Sticky-Style Column Header
            calendarHeaderRow(timeline: timeline, nowFraction: nowFraction, showNowLine: showNowLine)

            Rectangle()
              .fill(AppTheme.border)
              .frame(height: 1)

            // Rows with Continuous Background Gridlines & Foreground Now Line
            ZStack(alignment: .topLeading) {
              // Layer 1: Continuous vertical grid & weekend/today column tint
              HStack(spacing: 0) {
                Color.clear
                  .frame(width: leftColumnWidth + 1)
                timelineGridBackdrop(timeline: timeline)
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
              }
              .allowsHitTesting(false)

              // Layer 2: Gantt Rows
              VStack(spacing: 0) {
                ForEach(Array(timeline.rows.enumerated()), id: \.element.id) { idx, row in
                  if idx > 0 {
                    Rectangle()
                      .fill(AppTheme.borderSoft)
                      .frame(height: 1)
                  }
                  ganttRowView(row: row, timeline: timeline)
                }
              }

              // Layer 3: Continuous "Now" Indicator Line spanning all rows
              if showNowLine {
                HStack(spacing: 0) {
                  Color.clear
                    .frame(width: leftColumnWidth + 1)
                  GeometryReader { proxy in
                    let x = proxy.size.width * nowFraction
                    Rectangle()
                      .fill(AppTheme.accent.opacity(colorScheme == .dark ? 0.78 : 0.72))
                      .frame(width: 1.5, height: proxy.size.height)
                      .shadow(color: AppTheme.accent.opacity(0.28), radius: 1.5)
                      .position(x: x, y: proxy.size.height / 2)
                  }
                }
                .allowsHitTesting(false)
              }
            }

            // Bottom Legend Footer
            Rectangle()
              .fill(AppTheme.borderSoft)
              .frame(height: 1)
            legendFooter
          }
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: Header & Controls

  private func workspaceHeader(timeline: QuotaWindowTimeline) -> some View {
    let hasHidden = timeline.rows.count < timeline.allRows.count
    let currentIdx = spanOptions.firstIndex(of: currentSpan) ?? 0
    let canZoomIn = currentIdx > 0
    let canZoomOut = currentIdx < spanOptions.count - 1

    return HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text("额度窗口")
          .font(.system(size: scaled(17, factor: uiScale), weight: .bold))
          .foregroundStyle(AppTheme.textPrimary)
        Text(formatRangeSubtitle(timeline: timeline, pageOffset: pageOffset))
          .font(.system(size: scaled(12.5, factor: uiScale)).monospacedDigit())
          .foregroundStyle(AppTheme.textSecondary)
      }

      Spacer(minLength: 8)

      HStack(spacing: 6) {
        // 1. Row Visibility Filter Popover Trigger (e.g. hide Antigravity Claude/GPT or individual rows)
        if !timeline.allRows.isEmpty {
          Button {
            showRowFilterPopover.toggle()
          } label: {
            HStack(spacing: 4) {
              Image(systemName: hasHidden ? "line.3.horizontal.decrease.circle.fill" : "eye")
                .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
                .foregroundStyle(hasHidden ? AppTheme.blueText : AppTheme.textSecondary)
              Text(hasHidden ? "显示 \(timeline.rows.count)/\(timeline.allRows.count)" : "显示项")
                .font(.system(size: scaled(11.5, factor: uiScale), weight: hasHidden ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(hasHidden ? AppTheme.blueText : AppTheme.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
              Image(systemName: "chevron.down")
                .font(.system(size: scaled(9, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textTertiary)
            }
            .padding(.horizontal, 8.5)
            .frame(height: scaled(28, factor: uiScale))
            .background(
              hasHidden ? AppTheme.blueSoft : AppTheme.segmentTrack,
              in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                  hasHidden ? AppTheme.accent.opacity(0.38) : AppTheme.borderSoft,
                  lineWidth: 0.75)
            )
            .fixedSize(horizontal: true, vertical: false)
            .plainHitTarget(cornerRadius: 8)
          }
          .buttonStyle(.plain)
          .help("勾选显示或隐藏各个账号与模型池（同步生效于顶部栏弹窗）")
          .popover(isPresented: $showRowFilterPopover, arrowEdge: .bottom) {
            rowVisibilityPopover(allRows: timeline.allRows)
          }
        }

        // 2. Time-Width Zoom Slider + Stepper (- [====o==] 3 天 +)
        HStack(spacing: 3) {
          Button {
            stepSpan(by: -1)
          } label: {
            Image(systemName: "minus")
              .font(.system(size: scaled(10, factor: uiScale), weight: .bold))
              .foregroundStyle(canZoomIn ? AppTheme.textSecondary : AppTheme.textTertiary.opacity(0.45))
              .frame(width: scaled(18, factor: uiScale), height: scaled(22, factor: uiScale))
              .plainHitTarget(cornerRadius: 5, showHoverEffect: canZoomIn)
          }
          .buttonStyle(.plain)
          .disabled(!canZoomIn)
          .help("拉近时间宽度（缩短显示范围）")

          Slider(value: spanIndexBinding, in: 0...Double(max(1, spanOptions.count - 1)), step: 1)
            .controlSize(.mini)
            .frame(width: scaled(54, factor: uiScale))
            .help("拖动调整时间轴宽度：\(spanOptions.map(\.label).joined(separator: " / "))")

          Button {
            stepSpan(by: 1)
          } label: {
            Image(systemName: "plus")
              .font(.system(size: scaled(10, factor: uiScale), weight: .bold))
              .foregroundStyle(canZoomOut ? AppTheme.textSecondary : AppTheme.textTertiary.opacity(0.45))
              .frame(width: scaled(18, factor: uiScale), height: scaled(22, factor: uiScale))
              .plainHitTarget(cornerRadius: 5, showHoverEffect: canZoomOut)
          }
          .buttonStyle(.plain)
          .disabled(!canZoomOut)
          .help("拉宽时间宽度（扩大显示范围）")

          Text(currentSpan.label)
            .font(.system(size: scaled(11, factor: uiScale), weight: .semibold).monospacedDigit())
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: scaled(34, factor: uiScale), alignment: .center)
            .padding(.trailing, 3)
        }
        .padding(.horizontal, 4)
        .frame(height: scaled(28, factor: uiScale))
        .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)

        // 3. Page Navigation (< | 今天 | >)
        HStack(spacing: 1.5) {
          Button {
            pageOffset -= 1
          } label: {
            Image(systemName: "chevron.left")
              .font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
              .foregroundStyle(AppTheme.textSecondary)
              .frame(width: scaled(22, factor: uiScale), height: scaled(23, factor: uiScale))
              .plainHitTarget(cornerRadius: 5.5)
          }
          .buttonStyle(.plain)
          .help("向前翻页")

          Button {
            pageOffset = 0
          } label: {
            Text(currentSpan == .twelveHours ? "此刻" : "今天")
              .font(.system(size: scaled(11.5, factor: uiScale), weight: pageOffset == 0 ? .semibold : .medium))
              .foregroundStyle(pageOffset == 0 ? AppTheme.textPrimary : AppTheme.blueText)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .padding(.horizontal, 7.5)
              .frame(height: scaled(23, factor: uiScale))
              .background(
                pageOffset == 0 ? AppTheme.segmentActive : Color.clear,
                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
              .plainHitTarget(cornerRadius: 5.5, showHoverEffect: pageOffset != 0)
          }
          .buttonStyle(.plain)
          .help("回到当前时间")

          Button {
            pageOffset += 1
          } label: {
            Image(systemName: "chevron.right")
              .font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
              .foregroundStyle(AppTheme.textSecondary)
              .frame(width: scaled(22, factor: uiScale), height: scaled(23, factor: uiScale))
              .plainHitTarget(cornerRadius: 5.5)
          }
          .buttonStyle(.plain)
          .help("向后翻页")
        }
        .padding(2.5)
        .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)

        // 4. Scale Switcher (按周 | 5 小时)
        HStack(spacing: 1.5) {
          ForEach(timelineScales, id: \.shortLabel) { item in
            let active = scale == item
            Button {
              if scale != item {
                scale = item
                pageOffset = 0
              }
            } label: {
              Text(item.label)
                .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8.5)
                .frame(height: scaled(23, factor: uiScale))
                .background(
                  active ? AppTheme.segmentActive : Color.clear,
                  in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .shadow(color: active ? Color.black.opacity(0.10) : .clear, radius: 1, y: 0.5)
                .plainHitTarget(cornerRadius: 5.5, showHoverEffect: !active)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(2.5)
        .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)

        // 5. Manual Refresh
        Button {
          d.refresh(manual: true)
        } label: {
          Label(d.active.isEmpty ? "刷新" : "刷新中…", systemImage: "arrow.clockwise")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.bordered)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!d.active.isEmpty)
      }
    }
  }

  private func rowVisibilityPopover(allRows: [QuotaWindowRow]) -> some View {
    let hasAgyClaudePool = allRows.contains(where: \.isAgyClaudePool)
    let hiddenCount = allRows.filter { d.isTimelineRowHidden($0) }.count

    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("额度窗口显示项")
          .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Spacer()
        if hiddenCount > 0 {
          Button("全部显示") {
            d.resetTimelineRowFilters()
          }
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
          .buttonStyle(.plain)
          .foregroundStyle(AppTheme.blueText)
        }
      }

      if hasAgyClaudePool {
        Toggle(
          isOn: Binding(
            get: { d.prefs.hideTimelineAgyClaudePool },
            set: { newValue in
              d.prefs.hideTimelineAgyClaudePool = newValue
              if !newValue {
                for row in allRows where row.isAgyClaudePool {
                  d.prefs.hiddenTimelineRowIds.remove(row.id)
                }
              }
            }
          )
        ) {
          VStack(alignment: .leading, spacing: 1.5) {
            Text("一键隐藏 Antigravity · Claude / GPT")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textPrimary)
            Text("隐藏所有反重力账号的第三方池行")
              .font(.system(size: scaled(10.5, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }
        .toggleStyle(.switch)
        .controlSize(.small)

        Divider()
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(allRows) { row in
            let isShown = !d.isTimelineRowHidden(row)
            let brand = ProviderBrand.from(row.providerKey)
            Button {
              d.setTimelineRowVisible(row, visible: !isShown, allRows: allRows)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: isShown ? "checkmark.square.fill" : "square")
                  .font(.system(size: scaled(13.5, factor: uiScale)))
                  .foregroundStyle(isShown ? AppTheme.accent : AppTheme.textTertiary)
                ProviderLogo(brand: brand, size: scaled(13.5, factor: uiScale))
                VStack(alignment: .leading, spacing: 1) {
                  Text(row.title)
                    .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                    .foregroundStyle(isShown ? AppTheme.textPrimary : AppTheme.textTertiary)
                    .lineLimit(1)
                  if let sub = row.subtitle, !sub.isEmpty {
                    Text(sub)
                      .font(.system(size: scaled(10.5, factor: uiScale)))
                      .foregroundStyle(AppTheme.textTertiary)
                      .lineLimit(1)
                  }
                }
                Spacer(minLength: 4)
              }
              .padding(.horizontal, 6)
              .padding(.vertical, 4.5)
              .contentShape(Rectangle())
              .plainHitTarget(cornerRadius: 6)
            }
            .buttonStyle(.plain)
          }
        }
      }
      .frame(maxHeight: 300)

      Text("同步生效于主窗口「额度窗口」与顶部栏「窗口」标签")
        .font(.system(size: scaled(10.5, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
    }
    .padding(14)
    .frame(width: scaled(286, factor: uiScale))
  }

  private func recommendationBanner(
    _ rec: QuotaWindowRecommendation, timeline: QuotaWindowTimeline
  ) -> some View {
    let matchedRow = timeline.rows.first(where: { $0.id == rec.rowId })
    let brand = matchedRow.map { ProviderBrand.from($0.providerKey) } ?? .gemini
    let subText = timelineOptionalText(rec.subtitle)
    let remPct = Int(min(100, max(0, rec.remaining)).rounded())
    let hoursText = formatHoursUntilReset(rec.hoursUntilReset)

    return HStack(spacing: 10) {
      HStack(spacing: 7) {
        Image(systemName: "sparkles")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(brand.textColor)
        Text("错峰建议：")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(brand.textColor)
        Text("优先消耗")
          .font(.system(size: scaled(12.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
        if let matchedRow {
          ProviderLogo(brand: ProviderBrand.from(matchedRow.providerKey), size: scaled(14, factor: uiScale))
        }
        Text(subText.map { "\(rec.title)（\($0)）" } ?? rec.title)
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
          .lineLimit(1)
      }

      Spacer(minLength: 8)

      HStack(spacing: 6) {
        Text("\(hoursText) 后重置")
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
          .foregroundStyle(AppTheme.amberText)
        Text("·")
          .foregroundStyle(AppTheme.textTertiary)
        Text("仍余 \(remPct)%")
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
          .foregroundStyle(brand.textColor)
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 3.5)
      .background(AppTheme.surface.opacity(colorScheme == .dark ? 0.65 : 0.85), in: Capsule())
      .overlay(Capsule().strokeBorder(brand.accentColor.opacity(0.25), lineWidth: 0.75))
    }
    .padding(.horizontal, 13)
    .padding(.vertical, 9)
    .background(brand.softColor.opacity(colorScheme == .dark ? 0.75 : 0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(brand.accentColor.opacity(0.28), lineWidth: 0.85)
    )
  }

  // MARK: Calendar Column Header

  private func calendarHeaderRow(
    timeline: QuotaWindowTimeline, nowFraction: Double, showNowLine: Bool
  ) -> some View {
    let columns = buildAxisColumns(for: timeline)
    let cal = Calendar.current

    return HStack(spacing: 0) {
      HStack(spacing: 6) {
        Text("账号与额度池")
          .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textSecondary)
        Text("\(timeline.rows.count)")
          .font(.system(size: scaled(10.5, factor: uiScale), weight: .semibold).monospacedDigit())
          .foregroundStyle(AppTheme.textTertiary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1.5)
          .background(AppTheme.segmentTrack, in: Capsule())
        Spacer()
      }
      .padding(.horizontal, 12)
      .frame(width: leftColumnWidth, height: headerHeight)

      Rectangle()
        .fill(AppTheme.border)
        .frame(width: 1, height: headerHeight)

      GeometryReader { proxy in
        let w = proxy.size.width
        ZStack(alignment: .topLeading) {
          if timeline.scale == .weekly {
            let dense3w = timeline.span == .threeWeeks
            let dense4w = timeline.span == .fourWeeks
            ForEach(columns) { seg in
              let segW = max(1, (seg.endFraction - seg.startFraction) * w)
              let x = seg.startFraction * w
              let isToday = cal.isDate(seg.date, inSameDayAs: timeline.now)
              let isWeekend = cal.isDateInWeekend(seg.date)
              let weekdayText = (dense3w || dense4w)
                ? TimelineFormatters.weekdaySingle.string(from: seg.date)
                : TimelineFormatters.weekdayShort.string(from: seg.date)
              let dateText: String = {
                if dense4w {
                  let day = cal.component(.day, from: seg.date)
                  if seg.id % 7 == 0 || day == 1 {
                    return TimelineFormatters.monthDayCompact.string(from: seg.date)
                  }
                  return TimelineFormatters.dayOnly.string(from: seg.date)
                }
                if dense3w {
                  return TimelineFormatters.monthDayCompact.string(from: seg.date)
                }
                return TimelineFormatters.monthDay.string(from: seg.date)
              }()

              ZStack(alignment: .top) {
                if isToday {
                  AppTheme.accentSoft.opacity(colorScheme == .dark ? 0.55 : 0.70)
                } else if isWeekend {
                  AppTheme.segmentTrack.opacity(colorScheme == .dark ? 0.55 : 0.65)
                }

                VStack(spacing: 1) {
                  Text(weekdayText)
                    .font(.system(size: scaled(dense4w ? 9.5 : 10, factor: uiScale), weight: isToday ? .semibold : .medium))
                    .foregroundStyle(isToday ? AppTheme.blueText : AppTheme.textTertiary)
                  Text(dateText)
                    .font(.system(size: scaled(dense4w ? 10 : (dense3w ? 10.5 : 11), factor: uiScale), weight: isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? AppTheme.blueText : AppTheme.textSecondary)
                }
                .padding(.top, showNowLine ? 6 : 12)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
              }
              .frame(width: segW, height: headerHeight, alignment: .top)
              .overlay(alignment: .leading) {
                if seg.id > 0 {
                  Rectangle()
                    .fill(seg.id % 7 == 0 ? AppTheme.border : AppTheme.borderSoft)
                    .frame(width: 0.75)
                }
              }
              .offset(x: x)
            }
          } else if timeline.span == .twelveHours {
            // 12-hour focused view: hourly ticks, labeled every 2 hours
            let ticks = timeline.tickDates
            let step = max(1, ticks.count > 8 ? 2 : 1)
            ForEach(Array(ticks.enumerated()), id: \.offset) { idx, tick in
              let frac = timeline.fraction(for: tick)
              if frac >= 0 && frac <= 1 {
                let x = frac * w
                Rectangle()
                  .fill(AppTheme.borderSoft)
                  .frame(width: 0.75, height: headerHeight)
                  .offset(x: x)

                if idx % step == 0 || idx == ticks.count - 1 {
                  let label = TimelineFormatters.hourMinute.string(from: tick)
                  let alignShift: CGFloat = frac < 0.04 ? 20 : (frac > 0.96 ? -20 : 0)
                  VStack(spacing: 1.5) {
                    if cal.component(.hour, from: tick) == 0 {
                      Text(TimelineFormatters.monthDayCompact.string(from: tick))
                        .font(.system(size: scaled(9.5, factor: uiScale), weight: .semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.blueText)
                    } else {
                      Text("整点")
                        .font(.system(size: scaled(9.5, factor: uiScale)))
                        .foregroundStyle(AppTheme.textTertiary.opacity(0.65))
                    }
                    Text(label)
                      .font(.system(size: scaled(11, factor: uiScale), weight: .medium).monospacedDigit())
                      .foregroundStyle(AppTheme.textSecondary)
                  }
                  .fixedSize()
                  .position(
                    x: min(max(24, x + alignShift), max(24, w - 24)),
                    y: showNowLine ? (headerHeight - 16) / 2 : headerHeight / 2)
                }
              }
            }
          } else {
            // Multi-day 5-hour view (1d / 2d / 3d): day start shows weekday + date, sub-ticks show HH:mm
            ForEach(columns) { seg in
              let segW = max(1, (seg.endFraction - seg.startFraction) * w)
              let x = seg.startFraction * w
              let isToday = cal.isDate(seg.date, inSameDayAs: timeline.now)

              ZStack(alignment: .top) {
                if isToday && seg.isDayStart {
                  AppTheme.accentSoft.opacity(colorScheme == .dark ? 0.35 : 0.48)
                }

                if seg.isDayStart {
                  VStack(spacing: 1) {
                    Text(TimelineFormatters.weekdaySingle.string(from: seg.date))
                      .font(.system(size: scaled(10, factor: uiScale), weight: isToday ? .semibold : .medium))
                      .foregroundStyle(isToday ? AppTheme.blueText : AppTheme.textTertiary)
                    Text(TimelineFormatters.monthDay.string(from: seg.date))
                      .font(.system(size: scaled(11, factor: uiScale), weight: isToday ? .bold : .semibold).monospacedDigit())
                      .foregroundStyle(isToday ? AppTheme.blueText : AppTheme.textPrimary)
                  }
                  .padding(.top, showNowLine ? 6 : 12)
                } else {
                  Text(TimelineFormatters.hourMinute.string(from: seg.date))
                    .font(.system(size: scaled(11, factor: uiScale), weight: .medium).monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.top, showNowLine ? 13 : 19)
                }
              }
              .frame(width: segW, height: headerHeight, alignment: .top)
              .overlay(alignment: .leading) {
                if seg.id > 0 {
                  Rectangle()
                    .fill(seg.isDayStart ? AppTheme.border : AppTheme.borderSoft)
                    .frame(width: seg.isDayStart ? 1 : 0.75)
                }
              }
              .offset(x: x)
            }
          }

          // "此刻" capsule marker at the dedicated bottom strip of header
          if showNowLine {
            let clampedX = min(max(20, nowFraction * w), max(20, w - 20))
            Text("此刻")
              .font(.system(size: scaled(9, factor: uiScale), weight: .bold))
              .foregroundStyle(Color.white)
              .padding(.horizontal, 5.5)
              .padding(.vertical, 1)
              .background(AppTheme.accent, in: Capsule())
              .position(x: clampedX, y: headerHeight - 8)
          }
        }
      }
      .frame(height: headerHeight)
    }
    .background(AppTheme.toolbarBackground.opacity(0.75))
  }

  // MARK: Grid Backdrop

  private func timelineGridBackdrop(timeline: QuotaWindowTimeline) -> some View {
    let columns = buildAxisColumns(for: timeline)
    let cal = Calendar.current

    return GeometryReader { proxy in
      let w = proxy.size.width
      let h = proxy.size.height
      ZStack(alignment: .topLeading) {
        if timeline.scale == .weekly {
          ForEach(columns) { seg in
            let segW = max(1, (seg.endFraction - seg.startFraction) * w)
            let x = seg.startFraction * w
            let isToday = cal.isDate(seg.date, inSameDayAs: timeline.now)
            let isWeekend = cal.isDateInWeekend(seg.date)

            if isToday {
              Rectangle()
                .fill(AppTheme.accentSoft.opacity(colorScheme == .dark ? 0.22 : 0.30))
                .frame(width: segW, height: h)
                .offset(x: x)
            } else if isWeekend {
              Rectangle()
                .fill(AppTheme.segmentTrack.opacity(colorScheme == .dark ? 0.32 : 0.42))
                .frame(width: segW, height: h)
                .offset(x: x)
            }

            if seg.id > 0 {
              Rectangle()
                .fill(seg.id % 7 == 0 ? AppTheme.border : AppTheme.borderSoft)
                .frame(width: 0.75, height: h)
                .offset(x: x)
            }
          }
        } else if timeline.span == .twelveHours {
          ForEach(Array(timeline.tickDates.enumerated()), id: \.offset) { idx, tick in
            let frac = timeline.fraction(for: tick)
            if frac > 0.001 && frac < 0.999 {
              Rectangle()
                .fill(idx % 2 == 0 ? AppTheme.borderSoft : AppTheme.borderSoft.opacity(0.5))
                .frame(width: 0.75, height: h)
                .offset(x: frac * w)
            }
          }
        } else {
          ForEach(columns) { seg in
            if seg.id > 0 {
              Rectangle()
                .fill(seg.isDayStart ? AppTheme.border : AppTheme.borderSoft.opacity(0.75))
                .frame(width: seg.isDayStart ? 1 : 0.75, height: h)
                .offset(x: seg.startFraction * w)
            }
          }
        }
      }
    }
  }

  // MARK: Individual Gantt Row

  private func ganttRowView(row: QuotaWindowRow, timeline: QuotaWindowTimeline) -> some View {
    let brand = ProviderBrand.from(row.providerKey)
    let isHovered = hoveredRowId == row.id

    return HStack(spacing: 0) {
      // Left Identity Column
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          ProviderLogo(brand: brand, size: scaled(15, factor: uiScale))
          Text(row.title)
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
          if row.isStale {
            Image(systemName: "clock.badge.exclamationmark")
              .font(.system(size: scaled(10.5, factor: uiScale)))
              .foregroundStyle(AppTheme.amberText)
              .help("观测快照较旧")
          }
          Spacer(minLength: 4)
          Text(row.scale.shortLabel)
            .font(.system(size: scaled(10, factor: uiScale), weight: .semibold, design: .monospaced))
            .foregroundStyle(brand.textColor)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(brand.softColor, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }

        HStack(spacing: 5) {
          if let sub = row.subtitle, !sub.isEmpty {
            Text(sub)
              .font(.system(size: scaled(11, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
              .lineLimit(1)
          }
          Spacer(minLength: 2)
          ForEach(row.companionBadges.prefix(2), id: \.id) { badge in
            let bPct = Int((d.prefs.used ? 100 - badge.remaining : badge.remaining).rounded())
            let bLow = badge.remaining <= d.prefs.threshold
            Text("\(badge.label) \(bPct)%")
              .font(.system(size: scaled(10, factor: uiScale), weight: .medium).monospacedDigit())
              .foregroundStyle(bLow ? AppTheme.amberText : AppTheme.textSecondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 1.5)
              .background(
                bLow ? AppTheme.amberSoft : AppTheme.segmentTrack,
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
              .fixedSize(horizontal: true, vertical: false)
          }
        }
      }
      .padding(.horizontal, 12)
      .frame(width: leftColumnWidth, height: rowHeight, alignment: .center)

      Rectangle()
        .fill(AppTheme.border)
        .frame(width: 1, height: rowHeight)

      // Right Timeline Track
      GeometryReader { proxy in
        ganttRowTrack(row: row, timeline: timeline, width: proxy.size.width, height: proxy.size.height)
      }
      .frame(height: rowHeight)
    }
    .background(isHovered ? AppTheme.surfaceSecondary.opacity(0.45) : Color.clear)
    .contentShape(Rectangle())
    .onHover { hovering in
      hoveredRowId = hovering ? row.id : (hoveredRowId == row.id ? nil : hoveredRowId)
    }
    .onTapGesture {
      d.openTimelineRowTarget(row)
    }
    .help(rowTooltipText(row, now: timeline.now, showUsed: d.prefs.used))
  }

  @ViewBuilder
  private func ganttRowTrack(
    row: QuotaWindowRow, timeline: QuotaWindowTimeline, width: CGFloat, height: CGFloat
  ) -> some View {
    let brand = ProviderBrand.from(row.providerKey)
    let barHeight = scaled(26, factor: uiScale)
    let clampedRem = min(100, max(0, row.remaining))
    let displayPct = Int((d.prefs.used ? 100 - clampedRem : clampedRem).rounded())
    let style = resolveBarVisualStyle(remaining: clampedRem, brand: brand, threshold: d.prefs.threshold)

    ZStack(alignment: .leading) {
      switch row.state {
      case .active:
        let segments = row.cycleSegments(in: timeline.axisStart, to: timeline.axisEnd)

        // 1. Past cycles (已结束: 暗淡实色胶囊框) & Future cycles (即将开始: 暗淡虚线胶囊框)
        ForEach(segments.filter { $0.kind != .current }) { seg in
          cyclePillBar(
            segment: seg, timeline: timeline, width: width, barHeight: barHeight, scale: row.scale)
        }

        // 2. Current active window bar (当前窗口: 高亮品牌色进度胶囊框)
        if let current = segments.first(where: { $0.kind == .current }), let reset = row.resetAt {
          let visStart = max(0, min(1, timeline.fraction(for: current.start)))
          let visEnd = max(0, min(1, timeline.fraction(for: current.end)))

          if visEnd > visStart {
            let gap: CGFloat = 1
            let barX = visStart * width + gap
            let barW = max(8, (visEnd - visStart) * width - gap * 2)
            let fillW = barW * (clampedRem / 100.0)
            let resetShort = formatResetCompact(reset, scale: row.scale)
            let pctText = d.prefs.used ? "已用 \(displayPct)%" : "\(displayPct)%"
            let fullLabel = "\(pctText) · \(resetShort)"
            let fullThreshold = scaled(row.scale == .fiveHour ? 92 : 126, factor: uiScale)
            let compactFiveHourThreshold = scaled(54, factor: uiScale)

            ZStack(alignment: .leading) {
              // Pastel base track
              Capsule()
                .fill(style.trackFill.opacity(colorScheme == .dark ? 0.72 : 0.85))

              // Remaining inner fill (translucent wash + crisp bottom accent bar)
              if fillW > 0.5 {
                VStack(spacing: 0) {
                  Rectangle()
                    .fill(style.fillGradient)
                    .opacity(colorScheme == .dark ? 0.44 : 0.28)
                  Rectangle()
                    .fill(style.fillGradient)
                    .frame(height: 2.5)
                }
                .frame(width: fillW, height: barHeight)
              }

              // Inside label
              if barW >= fullThreshold {
                HStack(spacing: 3) {
                  Text(pctText)
                    .font(.system(size: scaled(11, factor: uiScale), weight: .bold).monospacedDigit())
                    .foregroundStyle(style.isWarning ? style.textColor : AppTheme.textPrimary)
                  Text("·")
                    .foregroundStyle(AppTheme.textTertiary)
                  Text(resetShort)
                    .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium).monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
              } else if row.scale == .fiveHour && barW >= compactFiveHourThreshold {
                Text("\(displayPct)% · \(resetShort)")
                  .font(.system(size: scaled(9.5, factor: uiScale), weight: .semibold).monospacedDigit())
                  .foregroundStyle(style.isWarning ? style.textColor : AppTheme.textPrimary)
                  .lineLimit(1)
                  .minimumScaleFactor(0.72)
                  .padding(.horizontal, 5)
              } else if barW >= scaled(34, factor: uiScale) {
                Text("\(displayPct)%")
                  .font(.system(size: scaled(10.5, factor: uiScale), weight: .bold).monospacedDigit())
                  .foregroundStyle(style.isWarning ? style.textColor : AppTheme.textPrimary)
                  .lineLimit(1)
                  .padding(.horizontal, 5)
              }
            }
            .frame(width: barW, height: barHeight, alignment: .leading)
            .clipShape(Capsule())
            .overlay(
              Capsule()
                .strokeBorder(style.borderColor, lineWidth: 1.1)
            )
            .offset(x: barX)

            // Outside fallback chip only when bar is ultra-narrow
            if barW < scaled(34, factor: uiScale) {
              let labelW = scaled(92, factor: uiScale)
              let placeRight = (width - (barX + barW)) >= labelW + 8
              let labelX = placeRight ? (barX + barW + 5) : max(6, barX - labelW - 5)
              Text(fullLabel)
                .font(.system(size: scaled(10, factor: uiScale), weight: .semibold).monospacedDigit())
                .foregroundStyle(style.isWarning ? style.textColor : AppTheme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                  AppTheme.surface.opacity(colorScheme == .dark ? 0.90 : 0.95),
                  in: Capsule())
                .overlay(Capsule().strokeBorder(AppTheme.borderSoft, lineWidth: 0.6))
                .offset(x: labelX)
            }
          }

          // 3. Estimated depletion marker if earlier than reset and inside visible axis
          if let dep = row.estimatedDepletion, dep < reset {
            let depFrac = timeline.fraction(for: dep)
            if depFrac >= 0 && depFrac <= 1 {
              let depX = depFrac * width
              VStack(spacing: 0) {
                Circle()
                  .fill(AppTheme.red)
                  .frame(width: 6, height: 6)
                RoundedRectangle(cornerRadius: 1)
                  .fill(AppTheme.red)
                  .frame(width: 2, height: barHeight + 2)
              }
              .shadow(color: AppTheme.red.opacity(0.35), radius: 2)
              .offset(x: depX - 3, y: -3)
              .help("预计耗尽：\(TimelineFormatters.fullDateTime.string(from: dep))（早于重置）")
            }
          }
        }

      case .idleFull:
        HStack(spacing: 6) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: scaled(11.5, factor: uiScale)))
          Text("满额可用 · 首次使用后启动周期")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
            .lineLimit(1)
        }
        .foregroundStyle(AppTheme.greenText)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: barHeight)
        .background(
          AppTheme.greenSoft.opacity(colorScheme == .dark ? 0.50 : 0.65),
          in: Capsule())
        .overlay(
          Capsule()
            .strokeBorder(
              AppTheme.green.opacity(0.42),
              style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
        )
        .padding(.horizontal, 10)

      case .unknownReset:
        HStack(spacing: 6) {
          Image(systemName: "clock.badge.questionmark")
            .font(.system(size: scaled(11.5, factor: uiScale)))
          Text(d.prefs.used ? "已用 \(displayPct)% · 重置时间未知" : "剩余 \(displayPct)% · 重置时间未知")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium).monospacedDigit())
            .lineLimit(1)
        }
        .foregroundStyle(AppTheme.textSecondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: barHeight)
        .background(AppTheme.segmentTrack, in: Capsule())
        .overlay(Capsule().strokeBorder(AppTheme.border, lineWidth: 0.85))
        .padding(.horizontal, 10)

      case .expiredPendingRefresh:
        HStack(spacing: 6) {
          Image(systemName: "arrow.clockwise.circle")
            .font(.system(size: scaled(11.5, factor: uiScale)))
          Text("周期已过 · 待刷新")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
            .lineLimit(1)
        }
        .foregroundStyle(AppTheme.amberText)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: barHeight)
        .background(
          AppTheme.amberSoft.opacity(colorScheme == .dark ? 0.65 : 0.78),
          in: Capsule())
        .overlay(Capsule().strokeBorder(AppTheme.amber.opacity(0.45), lineWidth: 0.9))
        .padding(.horizontal, 10)
      }
    }
    .frame(width: width, height: height, alignment: .leading)
    .clipped()
  }

  /// Renders past (dim solid capsule) and future (dim dashed capsule) window blocks.
  @ViewBuilder
  private func cyclePillBar(
    segment: QuotaWindowCycleSegment, timeline: QuotaWindowTimeline,
    width: CGFloat, barHeight: CGFloat, scale: QuotaWindowScale
  ) -> some View {
    let visStart = max(0, min(1, timeline.fraction(for: segment.start)))
    let visEnd = max(0, min(1, timeline.fraction(for: segment.end)))
    if visEnd > visStart {
      let gap: CGFloat = 1.5
      let barX = visStart * width + gap
      let barW = max(4, (visEnd - visStart) * width - gap * 2)
      let minLabelW = scaled(scale == .fiveHour ? 38 : 74, factor: uiScale)
      let label = formatResetCompact(segment.end, scale: scale)

      if segment.kind == .past {
        // Past / ended cycle: muted solid fill capsule (已结束 · 暗淡实色框)
        ZStack(alignment: .leading) {
          Capsule()
            .fill(AppTheme.surfaceSecondary.opacity(colorScheme == .dark ? 0.62 : 0.85))
          if barW >= minLabelW {
            Text(label)
              .font(.system(size: scaled(10, factor: uiScale), weight: .medium).monospacedDigit())
              .foregroundStyle(AppTheme.textTertiary.opacity(0.82))
              .lineLimit(1)
              .padding(.horizontal, 8)
          }
        }
        .frame(width: barW, height: barHeight, alignment: .leading)
        .overlay(
          Capsule()
            .strokeBorder(AppTheme.borderSoft.opacity(colorScheme == .dark ? 0.75 : 0.95), lineWidth: 0.85)
        )
        .offset(x: barX)
      } else {
        // Upcoming / future cycle: muted dashed outline capsule (即将开始 · 暗淡虚线框)
        ZStack(alignment: .leading) {
          Capsule()
            .fill(AppTheme.surfaceSecondary.opacity(colorScheme == .dark ? 0.16 : 0.28))
          if barW >= minLabelW {
            Text(label)
              .font(.system(size: scaled(10, factor: uiScale), weight: .medium).monospacedDigit())
              .foregroundStyle(AppTheme.textTertiary.opacity(0.75))
              .lineLimit(1)
              .padding(.horizontal, 8)
          }
        }
        .frame(width: barW, height: barHeight, alignment: .leading)
        .overlay(
          Capsule()
            .strokeBorder(
              AppTheme.border.opacity(colorScheme == .dark ? 0.85 : 0.95),
              style: StrokeStyle(lineWidth: 0.9, dash: [3.5, 2.5]))
        )
        .offset(x: barX)
      }
    }
  }

  private var legendFooter: some View {
    HStack(spacing: 14) {
      HStack(spacing: 5) {
        Capsule()
          .fill(AppTheme.surfaceSecondary.opacity(colorScheme == .dark ? 0.68 : 0.9))
          .overlay(Capsule().strokeBorder(AppTheme.borderSoft, lineWidth: 0.8))
          .frame(width: 16, height: 9)
        Text("已结束")
      }
      HStack(spacing: 5) {
        Capsule()
          .fill(AppTheme.tealSoft)
          .overlay(Capsule().strokeBorder(AppTheme.teal.opacity(0.55), lineWidth: 0.9))
          .frame(width: 16, height: 9)
        Text("当前窗口")
      }
      HStack(spacing: 5) {
        Capsule()
          .strokeBorder(
            AppTheme.textTertiary.opacity(0.65),
            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2]))
          .frame(width: 16, height: 9)
        Text("即将开始")
      }
      HStack(spacing: 5) {
        Rectangle()
          .fill(AppTheme.accent)
          .frame(width: 2, height: 10)
        Text("此刻")
      }
      HStack(spacing: 5) {
        Circle()
          .fill(AppTheme.red)
          .frame(width: 6, height: 6)
        Text("预计提前耗尽")
      }

      Spacer()

      Text("点击行跳转对应请求记录")
        .foregroundStyle(AppTheme.textTertiary)
    }
    .font(.system(size: scaled(11, factor: uiScale)))
    .foregroundStyle(AppTheme.textSecondary)
    .padding(.horizontal, 14)
    .padding(.vertical, 8.5)
    .background(AppTheme.toolbarBackground.opacity(0.55))
  }
}

// MARK: - 2. Compact Menu Bar Popover Section (`PopoverTab.window`)

struct PopoverQuotaWindowSection: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @Environment(\.colorScheme) private var colorScheme
  let openTimeline: () -> Void
  @State private var scale: QuotaWindowScale = .weekly

  private var leftColWidth: CGFloat {
    d.prefs.uiScale == .comfortable ? 118 : 108
  }

  private var rightColWidth: CGFloat {
    d.prefs.uiScale == .comfortable ? 58 : 52
  }

  private var rowSpacing: CGFloat { 6 }

  private var popoverSpan: QuotaWindowSpan {
    scale == .weekly ? .twoWeeks : .oneDay
  }

  private func keyRulerTicks(for timeline: QuotaWindowTimeline) -> [(fraction: Double, label: String)] {
    let fractions: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
    let span = timeline.axisEnd.timeIntervalSince(timeline.axisStart)
    guard span > 0 else { return [] }
    return fractions.map { f in
      let rawDate = timeline.axisStart.addingTimeInterval(span * f)
      let displayDate: Date = {
        if timeline.scale == .weekly && f >= 0.99 {
          return Calendar.current.date(byAdding: .second, value: -1, to: rawDate) ?? rawDate
        }
        return rawDate
      }()
      let label: String = {
        switch timeline.scale {
        case .weekly:
          return TimelineFormatters.monthDayCompact.string(from: displayDate)
        case .fiveHour:
          return f >= 0.99 ? "24:00" : TimelineFormatters.hourMinute.string(from: displayDate)
        }
      }()
      return (f, label)
    }
  }

  var body: some View {
    let timeline = QuotaWindowTimelineBuilder.build(
      quotas: d.visible,
      scale: scale,
      span: popoverSpan,
      pageOffset: 0,
      hiddenRowIds: d.prefs.hiddenTimelineRowIds,
      hideAgyClaudePool: d.prefs.hideTimelineAgyClaudePool,
      now: d.now
    )
    let nowFraction = timeline.fraction(for: timeline.now)
    let showNowLine = nowFraction >= 0 && nowFraction <= 1

    VStack(alignment: .leading, spacing: 0) {
      // 1. Compact Top Controls Row
      HStack(spacing: 7) {
        HStack(spacing: 2) {
          ForEach(timelineScales, id: \.shortLabel) { item in
            let active = scale == item
            Button {
              scale = item
            } label: {
              Text(item == .weekly ? "按周" : "5h")
                .font(.system(size: scaled(11, factor: uiScale), weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                  active ? AppTheme.segmentActive : Color.clear,
                  in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .shadow(color: active ? Color.black.opacity(0.10) : .clear, radius: 0.8, y: 0.5)
                .plainHitTarget(cornerRadius: 5, showHoverEffect: !active)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(2)
        .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

        Text(scale == .weekly ? "两周窗口" : "今日 24h")
          .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.textTertiary)
          .lineLimit(1)

        Spacer(minLength: 4)

        Button {
          openTimeline()
        } label: {
          HStack(spacing: 3) {
            Text("展开详情")
            Image(systemName: "arrow.up.right")
              .font(.system(size: scaled(9.5, factor: uiScale), weight: .semibold))
          }
          .font(.system(size: scaled(11, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.blueText)
          .padding(.horizontal, 7.5)
          .padding(.vertical, 3.5)
          .background(AppTheme.blueSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .strokeBorder(AppTheme.accent.opacity(0.26), lineWidth: 0.7)
          )
          .plainHitTarget(
            cornerRadius: 6,
            hoverFill: AppTheme.accentSoft,
            hoverBorder: AppTheme.accent.opacity(0.45))
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 14)
      .padding(.top, 9)
      .padding(.bottom, 7)

      // 2. Optional Recommendation Micro-Tip
      if let rec = timeline.recommendation {
        let hoursText = formatHoursUntilReset(rec.hoursUntilReset)
        let remPct = Int(min(100, max(0, rec.remaining)).rounded())
        let compactName: String = {
          let base = rec.title
            .replacingOccurrences(of: "Antigravity", with: "AGY")
            .replacingOccurrences(of: "Claude Code", with: "Claude")
          if let sub = timelineOptionalText(rec.subtitle),
            sub.contains("模型") || sub.contains("GPT")
          {
            return "\(base) \(sub)"
          }
          return base
        }()
        HStack(spacing: 5) {
          Image(systemName: "bolt.fill")
            .font(.system(size: scaled(9.5, factor: uiScale), weight: .bold))
            .foregroundStyle(AppTheme.amberText)
          Text("优先烧：\(compactName)（\(hoursText) 后重置 · 余 \(remPct)%）")
            .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium).monospacedDigit())
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 4.5)
        .background(AppTheme.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 6.5, style: .continuous)
            .strokeBorder(AppTheme.accent.opacity(0.24), lineWidth: 0.7)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 7)
      }

      if timeline.rows.isEmpty {
        VStack(spacing: 9) {
          Image(systemName: "calendar.day.timeline.left")
            .font(.system(size: scaled(22, factor: uiScale)))
            .foregroundStyle(AppTheme.textTertiary)
          Text(timeline.allRows.isEmpty ? "暂无周期型额度窗口" : "全部额度窗口行已隐藏")
            .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          Text(
            timeline.allRows.isEmpty
              ? "启用 Codex、Claude Code、Antigravity 或 Gemini 网页额度后，这里将展示统一重置时间轴。"
              : "可在主窗口「额度窗口」顶栏重新勾选显示项。"
          )
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
          .multilineTextAlignment(.center)
          Button(timeline.allRows.isEmpty ? "展开额度窗口" : "恢复全部显示") {
            if timeline.allRows.isEmpty {
              openTimeline()
            } else {
              d.resetTimelineRowFilters()
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
      } else {
        Rectangle()
          .fill(AppTheme.borderSoft)
          .frame(height: 1)
          .padding(.horizontal, 14)

        // 3. Mini Unified Axis Ruler
        let ticks = keyRulerTicks(for: timeline)
        HStack(spacing: rowSpacing) {
          Text("账号")
            .font(.system(size: scaled(10, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textTertiary)
            .frame(width: leftColWidth, alignment: .leading)

          GeometryReader { proxy in
            let w = proxy.size.width
            ZStack(alignment: .leading) {
              ForEach(Array(ticks.enumerated()), id: \.offset) { idx, tick in
                let labelView = Text(tick.label)
                  .font(.system(size: scaled(9.5, factor: uiScale), weight: .medium).monospacedDigit())
                  .foregroundStyle(AppTheme.textTertiary)
                  .fixedSize()
                if idx == 0 {
                  labelView
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if idx == ticks.count - 1 {
                  labelView
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                  labelView
                    .position(x: tick.fraction * w, y: proxy.size.height / 2)
                }
              }
            }
          }
          .frame(height: scaled(18, factor: uiScale))

          Text(d.prefs.used ? "已用/重置" : "余量/重置")
            .font(.system(size: scaled(10, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textTertiary)
            .frame(width: rightColWidth, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.top, 5)
        .padding(.bottom, 3)

        // 4. Compact Gantt Rows with Continuous Grid & Now Line
        ZStack(alignment: .topLeading) {
          // Vertical guide ticks aligned strictly to middle track
          HStack(spacing: rowSpacing) {
            Color.clear.frame(width: leftColWidth)
            GeometryReader { proxy in
              let w = proxy.size.width
              let h = proxy.size.height
              ZStack(alignment: .topLeading) {
                ForEach(Array(ticks.enumerated()), id: \.offset) { idx, tick in
                  if idx > 0 && idx < ticks.count - 1 {
                    Rectangle()
                      .fill(AppTheme.borderSoft)
                      .frame(width: 0.65, height: h)
                      .offset(x: tick.fraction * w)
                  }
                }
              }
            }
            Color.clear.frame(width: rightColWidth)
          }
          .padding(.horizontal, 14)
          .allowsHitTesting(false)

          // Rows list
          VStack(spacing: 0) {
            ForEach(Array(timeline.rows.enumerated()), id: \.element.id) { idx, row in
              if idx > 0 {
                Rectangle()
                  .fill(AppTheme.borderSoft.opacity(0.75))
                  .frame(height: 0.75)
                  .padding(.horizontal, 14)
              }
              popoverGanttRow(row: row, timeline: timeline)
            }
          }

          // Continuous "Now" Line across all rows
          if showNowLine {
            HStack(spacing: rowSpacing) {
              Color.clear.frame(width: leftColWidth)
              GeometryReader { proxy in
                let x = proxy.size.width * nowFraction
                ZStack(alignment: .top) {
                  Rectangle()
                    .fill(AppTheme.accent.opacity(colorScheme == .dark ? 0.90 : 0.85))
                    .frame(width: 1.25)
                  Circle()
                    .fill(AppTheme.accent)
                    .frame(width: 4.5, height: 4.5)
                    .offset(y: -2)
                }
                .frame(width: 5, height: proxy.size.height, alignment: .top)
                .position(x: x, y: proxy.size.height / 2)
              }
              Color.clear.frame(width: rightColWidth)
            }
            .padding(.horizontal, 14)
            .allowsHitTesting(false)
          }
        }
      }
    }
  }

  private func popoverGanttRow(row: QuotaWindowRow, timeline: QuotaWindowTimeline) -> some View {
    let brand = ProviderBrand.from(row.providerKey)
    let clampedRem = min(100, max(0, row.remaining))
    let displayPct = Int((d.prefs.used ? 100 - clampedRem : clampedRem).rounded())
    let style = resolveBarVisualStyle(remaining: clampedRem, brand: brand, threshold: d.prefs.threshold)
    let barH = scaled(14, factor: uiScale)
    let rowH = scaled(34, factor: uiScale)

    let resetShort: String = {
      switch row.state {
      case .active:
        return row.resetAt.map { "↻\(compactCountdown($0, now: timeline.now))" } ?? "—"
      case .idleFull:
        return "满额"
      case .unknownReset:
        return "未知"
      case .expiredPendingRefresh:
        return "待刷新"
      }
    }()

    return HStack(spacing: rowSpacing) {
      // Left Compact Name & Subtitle
      HStack(spacing: 5) {
        ProviderLogo(brand: brand, size: scaled(12.5, factor: uiScale))
        VStack(alignment: .leading, spacing: 1) {
          Text(compactPopoverTitle(for: row))
            .font(.system(size: scaled(11, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
          if let sub = row.subtitle, !sub.isEmpty {
            Text(sub)
              .font(.system(size: scaled(9.5, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
              .lineLimit(1)
          }
        }
      }
      .frame(width: leftColWidth, alignment: .leading)

      // Middle Mini Gantt Track
      GeometryReader { proxy in
        let w = proxy.size.width
        ZStack(alignment: .leading) {
          switch row.state {
          case .active:
            let segments = row.cycleSegments(in: timeline.axisStart, to: timeline.axisEnd)

            // Past solid dim & future dashed dim capsules
            ForEach(segments.filter { $0.kind != .current }) { seg in
              let s0 = max(0, min(1, timeline.fraction(for: seg.start)))
              let s1 = max(0, min(1, timeline.fraction(for: seg.end)))
              if s1 > s0 {
                let segW = max(3, (s1 - s0) * w - 2)
                let segX = s0 * w + 1
                if seg.kind == .past {
                  Capsule()
                    .fill(AppTheme.surfaceSecondary.opacity(colorScheme == .dark ? 0.65 : 0.85))
                    .overlay(Capsule().strokeBorder(AppTheme.borderSoft, lineWidth: 0.7))
                    .frame(width: segW, height: barH)
                    .offset(x: segX)
                } else {
                  Capsule()
                    .fill(AppTheme.surfaceSecondary.opacity(colorScheme == .dark ? 0.16 : 0.28))
                    .overlay(
                      Capsule()
                        .strokeBorder(
                          AppTheme.border.opacity(0.85),
                          style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
                    )
                    .frame(width: segW, height: barH)
                    .offset(x: segX)
                }
              }
            }

            // Current active window capsule
            if let current = segments.first(where: { $0.kind == .current }), let reset = row.resetAt {
              let visStart = max(0, min(1, timeline.fraction(for: current.start)))
              let visEnd = max(0, min(1, timeline.fraction(for: current.end)))
              if visEnd > visStart {
                let barX = visStart * w + 0.5
                let barW = max(5, (visEnd - visStart) * w - 1)
                let fillW = barW * (clampedRem / 100.0)

                ZStack(alignment: .leading) {
                  Capsule()
                    .fill(style.trackFill.opacity(colorScheme == .dark ? 0.78 : 0.88))
                  if fillW > 0.5 {
                    Rectangle()
                      .fill(style.fillGradient)
                      .opacity(colorScheme == .dark ? 0.82 : 0.76)
                      .frame(width: fillW, height: barH)
                  }
                }
                .frame(width: barW, height: barH, alignment: .leading)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(style.borderColor, lineWidth: 0.8))
                .offset(x: barX)
              }

              // Depletion warning notch
              if let dep = row.estimatedDepletion, dep < reset {
                let depFrac = timeline.fraction(for: dep)
                if depFrac >= 0 && depFrac <= 1 {
                  RoundedRectangle(cornerRadius: 0.75)
                    .fill(AppTheme.red)
                    .frame(width: 2, height: barH + 3)
                    .offset(x: depFrac * w - 1)
                }
              }
            }

          case .idleFull:
            Capsule()
              .fill(AppTheme.greenSoft.opacity(0.6))
              .overlay(
                Capsule()
                  .strokeBorder(AppTheme.green.opacity(0.45), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
              )
              .overlay {
                Text("满额可用")
                  .font(.system(size: scaled(9.5, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.greenText)
              }
              .frame(height: barH)

          case .unknownReset:
            Capsule()
              .fill(AppTheme.segmentTrack)
              .overlay(Capsule().strokeBorder(AppTheme.border, lineWidth: 0.7))
              .overlay {
                Text("重置未知")
                  .font(.system(size: scaled(9.5, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
              }
              .frame(height: barH)

          case .expiredPendingRefresh:
            Capsule()
              .fill(AppTheme.amberSoft.opacity(0.75))
              .overlay(Capsule().strokeBorder(AppTheme.amber.opacity(0.45), lineWidth: 0.7))
              .overlay {
                Text("周期已过 · 待刷新")
                  .font(.system(size: scaled(9.5, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.amberText)
              }
              .frame(height: barH)
          }
        }
        .frame(width: w, height: proxy.size.height, alignment: .leading)
        .clipped()
      }

      // Right Percentage & Reset Countdown
      VStack(alignment: .trailing, spacing: 1) {
        Text("\(displayPct)%")
          .font(.system(size: scaled(11, factor: uiScale), weight: .semibold).monospacedDigit())
          .foregroundStyle(style.isWarning ? style.textColor : AppTheme.textPrimary)
          .lineLimit(1)
        Text(resetShort)
          .font(.system(size: scaled(9.5, factor: uiScale), design: .monospaced))
          .foregroundStyle(row.state == .idleFull ? AppTheme.greenText : AppTheme.textTertiary)
          .lineLimit(1)
      }
      .frame(width: rightColWidth, alignment: .trailing)
    }
    .padding(.horizontal, 14)
    .frame(height: rowH)
    .contentShape(Rectangle())
    .onTapGesture {
      openTimeline()
    }
    .help(rowTooltipText(row, now: timeline.now, showUsed: d.prefs.used))
  }
}
