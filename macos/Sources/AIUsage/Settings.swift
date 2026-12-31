import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

#if !MONOLITHIC
  import UsageCore
#endif

@MainActor
private func chooseURL(folder: Bool = false, at: URL? = nil) -> URL? {
  let p = NSOpenPanel()
  p.canChooseFiles = !folder
  p.canChooseDirectories = folder
  p.showsHiddenFiles = true
  p.directoryURL = at
  return p.runModal() == .OK ? p.url : nil
}

@MainActor
private func chooseBackupDestination() -> URL? {
  let panel = NSSavePanel()
  let formatter = DateFormatter()
  formatter.dateFormat = "yyyyMMdd-HHmm"
  panel.nameFieldStringValue = "ai-usage-backup-\(formatter.string(from: Date())).sqlite"
  panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
  panel.canCreateDirectories = true
  return panel.runModal() == .OK ? panel.url : nil
}

// MARK: - Section Group Container

private struct SettingsGroupCard<HeaderTrailing: View, Content: View>: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let title: String
  @ViewBuilder var headerTrailing: () -> HeaderTrailing
  @ViewBuilder var content: () -> Content

  init(
    title: String,
    @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing = { EmptyView() },
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.title = title
    self.headerTrailing = headerTrailing
    self.content = content
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(title)
          .font(.system(size: scaled(13.5, factor: uiScale), weight: .bold))
          .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        headerTrailing()
      }
      .padding(.horizontal, 15)
      .padding(.vertical, 10)
      .background(AppTheme.surfaceSecondary)

      Rectangle().fill(AppTheme.borderSoft).frame(height: 1)

      VStack(spacing: 0) {
        content()
      }
      .background(AppTheme.surface)
    }
    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .strokeBorder(AppTheme.border, lineWidth: 1)
    )
  }
}

private struct SettingsRow<Control: View>: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let title: String
  var subtitle: String? = nil
  var led: StatusLED.State? = nil
  var showDivider: Bool = true
  @ViewBuilder var control: () -> Control

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .center, spacing: 14) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 7) {
            if let led { StatusLED(state: led, size: 7) }
            Text(title)
              .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
              .foregroundStyle(AppTheme.textPrimary)
          }
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(.system(size: scaled(11.5, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 10)
        control()
      }
      .padding(.horizontal, 15)
      .padding(.vertical, 11.5)

      if showDivider {
        Rectangle()
          .fill(AppTheme.borderSoft)
          .frame(height: 0.75)
          .padding(.leading, 15)
      }
    }
  }
}

// MARK: - Third-Party Status Chip (Shared between SourcesView & SettingsView)

private struct FallbackStatusChip: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let name: String
  let statusText: String
  let state: StatusLED.State

  var body: some View {
    HStack(spacing: 6) {
      StatusLED(state: state, size: 6.5)
      Text("\(name)：\(statusText)")
        .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
        .foregroundStyle(state == .inactive ? AppTheme.textTertiary : AppTheme.textPrimary)
        .lineLimit(1)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 4.5)
    .background(AppTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(AppTheme.border, lineWidth: 0.75)
    )
  }
}

// MARK: - Settings View

struct SettingsView: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @State private var deepSeekKey = ""
  @State private var manualCookieInput = ""
  @State private var managerAlias = ""
  @State private var webSlot = 0
  @State private var launchAtLogin = false
  @State private var editingPrice = Price()
  @State private var showPriceEditor = false
  @State private var priceSearch = ""

  private var filteredPricingRows: (displayed: [Price], totalCount: Int, usedCount: Int) {
    let all = d.effectivePrices
    let customKeys = Set(
      d.prefs.prices.map { $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    )
    let usedNames = d.usedModelNames.union(d.availableModels)

    if d.prefs.showAllPricingModels {
      let query = priceSearch.trimmingCharacters(in: .whitespacesAndNewlines)
      let shown =
        query.isEmpty
        ? all
        : all.filter { $0.model.localizedCaseInsensitiveContains(query) }
      return (shown, all.count, usedNames.count)
    }

    var matched = all.filter { p in
      let key = p.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if customKeys.contains(key) { return true }
      return usedNames.contains { p.matches(model: $0) }
    }
    if matched.isEmpty || usedNames.isEmpty {
      var seen = Set(matched.map { $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
      for builtin in DefaultPrices.builtin.prefix(10) {
        let key = builtin.model.lowercased()
        if !seen.contains(key) {
          seen.insert(key)
          if let effectiveItem = all.first(where: {
            $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
          }) {
            matched.append(effectiveItem)
          } else {
            matched.append(builtin)
          }
        }
      }
    }
    return (matched, all.count, usedNames.count)
  }

  private struct WindowOption: Identifiable {
    let id: String
    let bucketName: String
    let label: String
  }

  private var singleSourceIds: [String] {
    let raw = Set(d.enabled + d.visible.map(\.id) + [d.prefs.selected])
    return raw.sorted()
  }

  private var windowOptions: [WindowOption] {
    let buckets = d.visible.first { $0.id == d.prefs.selected }?.buckets ?? []
    var seen: [String: Int] = [:]
    return buckets.enumerated().map { idx, b in
      let count = seen[b.name, default: 0] + 1
      seen[b.name] = count
      let label = count > 1 ? "\(b.name) (#\(count))" : b.name
      return WindowOption(id: "\(idx)::\(b.name)", bucketName: b.name, label: label)
    }
  }

  private var selectedWindowOptionId: Binding<String> {
    Binding(
      get: {
        guard !d.prefs.window.isEmpty else { return "" }
        return windowOptions.first(where: { $0.bucketName == d.prefs.window })?.id ?? ""
      },
      set: { newId in
        if newId.isEmpty {
          d.prefs.window = ""
        } else if let opt = windowOptions.first(where: { $0.id == newId }) {
          d.prefs.window = opt.bucketName
        }
      }
    )
  }

  private func providerModuleToggle(key: String, label: String, brand: ProviderBrand) -> some View {
    let isVisible = d.isProviderVisible(key)
    return Button {
      d.setProviderVisible(key, !isVisible)
    } label: {
      HStack(spacing: 5) {
        if isVisible {
          Image(systemName: "checkmark")
            .font(.system(size: scaled(10.5, factor: uiScale), weight: .bold))
        }
        ProviderLogo(brand: brand, size: scaled(14.5, factor: uiScale))
          .opacity(isVisible ? 1.0 : 0.45)
        Text(label)
          .font(.system(size: scaled(12.5, factor: uiScale), weight: isVisible ? .semibold : .medium))
      }
      .foregroundStyle(isVisible ? AppTheme.textPrimary : AppTheme.textTertiary)
      .padding(.horizontal, 9.5)
      .padding(.vertical, 5.5)
      .background(
        isVisible ? brand.softColor : AppTheme.surfaceSecondary,
        in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
          .strokeBorder(isVisible ? brand.accentColor.opacity(0.45) : AppTheme.border, lineWidth: 0.85)
      )
      .plainHitTarget(cornerRadius: 7.5, showHoverEffect: !isVisible)
      .fixedSize(horizontal: true, vertical: false)
    }
    .buttonStyle(.plain)
    .help(isVisible ? "点击隐藏「\(label)」的全链路展示" : "点击恢复「\(label)」的全链路展示")
  }

  private func menuProviderToggle(key: String, label: String, brand: ProviderBrand) -> some View {
    let isChecked = d.prefs.menuProviders.contains(key)
    return Button {
      if isChecked {
        if d.prefs.menuProviders.count > 1 {
          d.prefs.menuProviders.removeAll { $0 == key }
        }
      } else {
        d.prefs.menuProviders.append(key)
      }
    } label: {
      HStack(spacing: 5) {
        if isChecked {
          Image(systemName: "checkmark")
            .font(.system(size: scaled(10.5, factor: uiScale), weight: .bold))
        }
        ProviderLogo(brand: brand, size: scaled(14.5, factor: uiScale))
        Text(label)
          .font(.system(size: scaled(12.5, factor: uiScale), weight: isChecked ? .semibold : .medium))
      }
      .foregroundStyle(isChecked ? AppTheme.textPrimary : AppTheme.textSecondary)
      .padding(.horizontal, 9.5)
      .padding(.vertical, 5.5)
      .background(
        isChecked ? AppTheme.accentSoft : AppTheme.surfaceSecondary,
        in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
          .strokeBorder(isChecked ? AppTheme.accent.opacity(0.45) : AppTheme.border, lineWidth: 0.85)
      )
      .plainHitTarget(cornerRadius: 7.5, showHoverEffect: !isChecked)
      .fixedSize(horizontal: true, vertical: false)
    }
    .buttonStyle(.plain)
  }

  var body: some View {
    @Bindable var state = d
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if !d.note.isEmpty {
          HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
              .font(.system(size: scaled(14, factor: uiScale)))
              .foregroundStyle(AppTheme.accent)
            Text(d.note)
              .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Button {
              d.note = ""
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(6)
                .plainHitTarget(cornerRadius: 6)
            }
            .buttonStyle(.plain)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(AppTheme.accent.opacity(0.32), lineWidth: 0.8)
          )
        }

        // 1. Top Local-Only Privacy & Security Trust Card
        privacyTrustCard

        // 2. Menu Bar & Appearance
        SettingsGroupCard(title: "板块展示与菜单栏外观") {
          HStack(spacing: 8) {
            if !d.prefs.hiddenProviders.isEmpty {
              Button("恢复全部板块") {
                d.prefs.hiddenProviders.removeAll()
              }
              .buttonStyle(.link)
              .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
            }
            Text("更改即时生效")
              .font(.system(size: scaled(11.5, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
          }
        } content: {
          SettingsRow(
            title: "板块全链路展示",
            subtitle: "取消勾选后全链路隐藏该供应商并停止刷新（不删本地历史，随时可恢复）"
          ) {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 6) {
                ForEach(Dashboard.allProviderModules, id: \.key) { mod in
                  providerModuleToggle(key: mod.key, label: mod.shortLabel, brand: mod.brand)
                }
              }
              WrappingHStack(spacing: 6, rowSpacing: 6) {
                ForEach(Dashboard.allProviderModules, id: \.key) { mod in
                  providerModuleToggle(key: mod.key, label: mod.shortLabel, brand: mod.brand)
                }
              }
            }
          }

          SettingsRow(
            title: "菜单栏显示形态",
            subtitle: "支持多供应商并行、单源数值或极简多图标（适合刘海屏）"
          ) {
            Picker("菜单栏显示形态", selection: $state.prefs.menuDisplayMode) {
              ForEach(MenuBarDisplayMode.allCases) { mode in
                Text(mode.label).tag(mode)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(286, factor: uiScale))
          }

          SettingsRow(
            title: "并行显示供应商",
            subtitle: "在「多供应商并行」与「极简图标」模式下常驻顶部菜单栏（仅显示已启用展示的板块）"
          ) {
            let visibleMenuItems: [(key: String, label: String, brand: ProviderBrand)] = [
              ("codex", "Codex", .codex),
              ("claude", "Claude", .claude),
              ("agy", "AGY", .agy),
              ("web", "Gemini", .gemini),
              ("deepseek", "DeepSeek", .deepseek),
            ].filter { d.isProviderVisible($0.key) }
            if visibleMenuItems.isEmpty {
              Text("已隐藏全部板块")
                .font(.system(size: scaled(12, factor: uiScale)))
                .foregroundStyle(AppTheme.textTertiary)
            } else {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                  ForEach(visibleMenuItems, id: \.key) { item in
                    menuProviderToggle(key: item.key, label: item.label, brand: item.brand)
                  }
                }
                WrappingHStack(spacing: 6, rowSpacing: 6) {
                  ForEach(visibleMenuItems, id: \.key) { item in
                    menuProviderToggle(key: item.key, label: item.label, brand: item.brand)
                  }
                }
              }
            }
          }

          SettingsRow(
            title: "单源主选与展示窗口",
            subtitle: "「单源数值」模式及小组件优先排序时使用的主监控源"
          ) {
            HStack(spacing: 10) {
              Picker("主要来源", selection: $state.prefs.selected) {
                ForEach(singleSourceIds, id: \.self) { id in
                  let label =
                    d.visible.first {
                      $0.id == id && (id.hasPrefix("manager-") || id.hasPrefix("cache-"))
                    }?.detail ?? title(id)
                  Text(label).tag(id)
                }
              }
              .labelsHidden()
              .frame(width: scaled(164, factor: uiScale))
              .onChange(of: d.prefs.selected) { _, _ in d.prefs.window = "" }

              Picker("窗口", selection: selectedWindowOptionId) {
                Text("首个可用窗口").tag("")
                ForEach(windowOptions) { opt in
                  Text(opt.label).tag(opt.id)
                }
              }
              .labelsHidden()
              .frame(width: scaled(150, factor: uiScale))
            }
          }

          SettingsRow(
            title: "百分比口径与低额度阈值",
            subtitle: "剩余低于阈值时菜单栏琥珀色告警，开启系统通知后即时提醒"
          ) {
            HStack(spacing: 14) {
              Toggle("显示已用%", isOn: $state.prefs.used)
                .toggleStyle(.switch)
                .controlSize(.small)
              HStack(spacing: 8) {
                Slider(value: $state.prefs.threshold, in: 1...50, step: 1)
                  .frame(width: 120)
                Text("\(Int(d.prefs.threshold))%")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold, design: .monospaced))
                  .foregroundStyle(AppTheme.amberText)
                  .frame(width: 40, alignment: .trailing)
              }
            }
          }

          SettingsRow(
            title: "系统通知与登录启动",
            subtitle: "额度跌破阈值或重置恢复时推送 macOS 原生通知"
          ) {
            HStack(spacing: 16) {
              Toggle(
                "低额度通知",
                isOn: Binding(
                  get: { d.prefs.alerts },
                  set: { v in
                    if !v {
                      d.prefs.alerts = false
                      return
                    }
                    Task {
                      d.prefs.alerts =
                        (try? await UNUserNotificationCenter.current().requestAuthorization(
                          options: [.alert, .sound])) ?? false
                      if !d.prefs.alerts { d.note = "请在系统设置中允许通知权限" }
                    }
                  }
                )
              )
              .toggleStyle(.switch)
              .controlSize(.small)

              Toggle(
                "登录时启动",
                isOn: Binding(
                  get: { launchAtLogin },
                  set: { v in
                    do {
                      if v {
                        try SMAppService.mainApp.register()
                      } else {
                        try SMAppService.mainApp.unregister()
                      }
                    } catch {
                      d.note = "请将应用放入「应用程序」目录并在系统设置中检查登录项"
                    }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                  }
                )
              )
              .toggleStyle(.switch)
              .controlSize(.small)
            }
          }

          SettingsRow(
            title: "弹窗反重力展示",
            subtitle: "默认仅展示当前活跃号以保证首屏一屏看完、零滚动；需要同时对比多号时可切换展开全部"
          ) {
            Picker("弹窗反重力展示", selection: $state.prefs.popoverShowAllAgyAccounts) {
              Text("当前活跃号（首屏不滚动）").tag(false)
              Text("同时展开全部账号").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(312, factor: uiScale))
          }

          SettingsRow(
            title: "全局费用币种",
            subtitle: String(
              format: "全应用估算费用统一按当前汇率（1 USD = ¥%.2f）实时折算展示",
              d.activeUsdToCnyRate)
          ) {
            Picker("全局费用币种", selection: $state.prefs.displayCurrency) {
              ForEach(DisplayCurrency.allCases) { curr in
                Text(curr.label).tag(curr)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(210, factor: uiScale))
          }

          SettingsRow(
            title: "界面字号尺度",
            subtitle: "标准符合 macOS HIG 舒适阅读，舒适大号整体放大 15% 专为 4K 高分屏优化"
          ) {
            Picker("界面字号尺度", selection: $state.prefs.uiScale) {
              ForEach(UIScale.allCases) { scale in
                Text(scale.label).tag(scale)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(256, factor: uiScale))
          }

          SettingsRow(
            title: "应用外观主题",
            subtitle: "支持 macOS Sequoia 深色、浅色或跟随系统自动切换",
            showDivider: false
          ) {
            Picker("外观", selection: $state.prefs.appearance) {
              Text("跟随系统").tag("system")
              Text("深色").tag("dark")
              Text("浅色").tag("light")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(230, factor: uiScale))
          }
        }

        // 3. Data Sources & Auto Discovery (Synced with SourcesView)
        SettingsGroupCard(title: "数据源与自动发现") {
          HStack(spacing: 8) {
            Button("在「数据来源」中管理") {
              d.section = .sources
            }
            .buttonStyle(.link)
            .font(.system(size: scaled(12, factor: uiScale), weight: .medium))

            let health = d.dataSourceHealthCount
            BadgePill(
              text: "\(health.healthy)/\(health.total) 就绪",
              tone: health.healthy == health.total && health.total > 0 ? .green : .amber)
          }
        } content: {
          SettingsRow(
            title: "自动发现本机配置（只读）",
            subtitle: d.discoveredConfigPath.map { "已发现：\($0)" }
              ?? "自动检测本机 Codex、AGY 与 monitor.config.json 账号别名映射",
            led: d.discoveredConfigPath != nil ? .ok : .warn
          ) {
            HStack(spacing: 10) {
              Button("重新检测本机配置") {
                Task { await d.redetectLocalConfig() }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)

              Toggle("", isOn: $state.prefs.autoDiscoverConfig)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
          }

          SettingsRow(
            title: "第三方只读降级（OpenCodex / Manager / CC Switch）",
            subtitle: "原生不可用或未填 DeepSeek Key 时自动只读降级兜底，绝不修改原软件配置",
            led: fallbackLEDState(
              enabled: d.prefs.enableThirdPartyFallback,
              text: d.openCodexStatusText,
              active: d.openCodexFallbackActive)
          ) {
            HStack(spacing: 10) {
              FallbackStatusChip(
                name: "OpenCodex",
                statusText: d.openCodexStatusText,
                state: fallbackLEDState(
                  enabled: d.prefs.enableThirdPartyFallback,
                  text: d.openCodexStatusText,
                  active: d.openCodexFallbackActive)
              )
              Toggle("", isOn: $state.prefs.enableThirdPartyFallback)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
          }

          SettingsRow(
            title: "可选自动增量补充历史（OpenCodex / CC Switch）",
            subtitle: "扫描时自动增量补充耗时、状态、费用与缺口记录；关闭则回归纯原生统计",
            led: d.prefs.autoSupplementHistory
              ? fallbackLEDState(enabled: true, text: d.ccSwitchFallbackStatusText)
              : .inactive
          ) {
            Toggle("", isOn: $state.prefs.autoSupplementHistory)
              .labelsHidden()
              .toggleStyle(.switch)
              .controlSize(.small)
          }

          let visibleSourceIds = ["codex", "claude", "agy", "deepseek"].filter { d.isProviderVisible($0) }
          ForEach(Array(visibleSourceIds.enumerated()), id: \.element) { idx, id in
            let brand = ProviderBrand.from(id)
            let isOn = d.prefs.sources.contains(id)
            let err = d.errors[id]
            let defaultSub: String = {
              if id == "claude" {
                return isOn ? "本地只读 ~/.claude.json 缓存，零网络请求" : "已暂停读取 Claude Code 本地缓存"
              }
              return isOn ? "已启用本地只读额度查询" : "已暂停此数据源轮询"
            }()
            SettingsRow(
              title: title(id),
              subtitle: err ?? defaultSub,
              led: !isOn ? .inactive : (err == nil ? .ok : .warn),
              showDivider: idx < visibleSourceIds.count - 1
            ) {
              HStack(spacing: 10) {
                ProviderLogo(brand: brand, size: scaled(15, factor: uiScale))
                intervalPicker(for: id)
                Toggle(
                  "",
                  isOn: Binding(
                    get: { d.prefs.sources.contains(id) },
                    set: { v in
                      d.setSource(id, enabled: v)
                      Task {
                        await d.save()
                        if v { d.refresh(manual: false) }
                      }
                    }
                  )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
              }
            }
          }
        }

        // 4. Gemini Web Configuration
        if d.isProviderVisible("gemini") {
        SettingsGroupCard(title: "Gemini 网页额度配置 · 每 \(d.prefs.geminiWebIntervalMinutes) 分钟") {
          HStack(spacing: 8) {
            Picker("Gemini 轮询间隔", selection: $state.prefs.geminiWebIntervalMinutes) {
              ForEach([10, 15, 30, 60, 120], id: \.self) { m in
                Text("每 \(m) 分钟").tag(m)
              }
            }
            .labelsHidden()
            .frame(width: scaled(110, factor: uiScale))

            BadgePill(text: d.prefs.geminiMode.label, tone: .blue)
          }
        } content: {
          SettingsRow(
            title: "额度获取模式",
            subtitle: "默认内存读取 Chrome Cookie（绝不落盘），支持手动 Cookie 与 WebKit 独立会话备选"
          ) {
            Picker("Gemini 模式", selection: $state.prefs.geminiMode) {
              ForEach(GeminiWebMode.allCases) { mode in
                Text(mode.label).tag(mode)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(286, factor: uiScale))
          }

          switch d.prefs.geminiMode {
          case .chromeAuto:
            SettingsRow(
              title: "Chrome Profile 目录名",
              subtitle: "仅在内存中读取该配置文件的 Cookie 请求 Google 官方接口，不写入数据库或日志",
              showDivider: false
            ) {
              HStack(spacing: 10) {
                TextField("Default", text: $state.prefs.geminiChromeProfile)
                  .textFieldStyle(.roundedBorder)
                  .font(.system(size: scaled(13, factor: uiScale)))
                  .frame(width: 164)
                Button("立即刷新") { d.refresh(manual: true) }
                  .buttonStyle(.bordered)
                  .controlSize(.regular)
              }
            }

          case .manualCookie:
            SettingsRow(
              title: "手动 Cookie（仅存 macOS 钥匙串）",
              subtitle: d.hasManualGeminiCookie
                ? "钥匙串已保存手动 Cookie，请求时仅在内存中附带"
                : "粘贴 Gemini 网页请求头 Cookie，仅加密存于本机钥匙串",
              led: d.hasManualGeminiCookie ? .ok : .warn,
              showDivider: false
            ) {
              HStack(spacing: 8) {
                if d.hasManualGeminiCookie {
                  BadgePill(text: "已存钥匙串", tone: .green)
                }
                SecureField("粘贴 Cookie Header…", text: $manualCookieInput)
                  .textFieldStyle(.roundedBorder)
                  .font(.system(size: scaled(13, factor: uiScale)))
                  .frame(width: 196)
                Button("保存") {
                  do {
                    try d.saveManualGeminiCookie(manualCookieInput)
                    manualCookieInput = ""
                    d.note = "Gemini 手动 Cookie 已保存至本机钥匙串"
                  } catch {
                    d.note = "Cookie 保存失败，请检查钥匙串权限"
                  }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(manualCookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("清除") {
                  do {
                    try d.clearManualGeminiCookie()
                    manualCookieInput = ""
                    d.note = "已清除手动 Gemini Cookie"
                  } catch {
                    d.note = "清除 Cookie 失败"
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
              }
            }

          case .webKitFallback:
            SettingsRow(
              title: "独立 WebKit 账号槽位 /u/\(webSlot)",
              subtitle: "登录状态由应用内置 WebKit 隔离管理，仅用于向 gemini.google.com 查询用量",
              showDivider: !d.prefs.slots.isEmpty
            ) {
              HStack(spacing: 8) {
                Stepper("/u/\(webSlot)", value: $webSlot, in: 0...9)
                  .monospacedDigit()
                Button("登录核对…") { WebLogin.shared.login(webSlot) }
                  .buttonStyle(.bordered)
                  .controlSize(.regular)
                Button("启用槽位") {
                  d.setSlot(webSlot, enabled: true)
                  d.refresh(manual: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                Button("清除会话") {
                  for s in d.prefs.slots { d.setSlot(s, enabled: false) }
                  Task {
                    await WebLogin.shared.clear()
                    await d.save()
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
              }
            }

            if !d.prefs.slots.isEmpty {
              SettingsRow(title: "已启用的 WebKit 槽位", showDivider: false) {
                HStack(spacing: 8) {
                  ForEach(d.prefs.slots.sorted(), id: \.self) { n in
                    HStack(spacing: 5) {
                      Text("槽位 \(n)")
                        .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                      Button {
                        d.setSlot(n, enabled: false)
                        Task { await d.save() }
                      } label: {
                        Image(systemName: "xmark.circle.fill")
                          .font(.system(size: scaled(12, factor: uiScale)))
                          .foregroundStyle(AppTheme.textTertiary)
                          .padding(3)
                          .contentShape(Circle())
                      }
                      .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(AppTheme.surfaceSecondary, in: Capsule())
                  }
                }
              }
            }
          }
        }
        }

        // 5. DeepSeek Keychain & AGY Manager Snapshots
        if d.isProviderVisible("deepseek") || d.isProviderVisible("agy") {
        SettingsGroupCard(title: "DeepSeek 钥匙串与 AGY Manager 快照") {
          HStack(spacing: 8) {
            if d.isProviderVisible("deepseek") {
              ProviderLogo(brand: .deepseek, size: scaled(15, factor: uiScale))
            }
            if d.isProviderVisible("agy") {
              ProviderLogo(brand: .agy, size: scaled(15, factor: uiScale))
            }
          }
        } content: {
          if d.isProviderVisible("deepseek") {
          SettingsRow(
            title: "DeepSeek API Key",
            subtitle: "仅加密存储于 macOS 系统钥匙串（Keychain），每 15 分钟只读查询账户余额",
            showDivider: d.isProviderVisible("agy")
          ) {
            HStack(spacing: 8) {
              SecureField("sk-…", text: $deepSeekKey)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: scaled(13, factor: uiScale)))
                .frame(width: 186)
              Button("保存并启用") {
                do {
                  try Vault.save(deepSeekKey)
                  deepSeekKey = ""
                  d.setSource("deepseek", enabled: true)
                  d.refresh(manual: true)
                  d.note = "DeepSeek API Key 已保存至钥匙串"
                } catch {
                  d.note = "钥匙串保存失败"
                }
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.regular)
              .disabled(deepSeekKey.isEmpty)

              Button("清除 Key") {
                do {
                  try Vault.save("")
                  d.setSource("deepseek", enabled: false)
                  deepSeekKey = ""
                  Task { await d.save() }
                  d.note = "已清除钥匙串中的 DeepSeek API Key"
                } catch {
                  d.note = "钥匙串操作失败"
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            }
          }
          }

          if d.isProviderVisible("agy") {
          SettingsRow(
            title: "添加 AGY Manager 多账号快照",
            subtitle: "只读解析账号 JSON 中的额度字段，绝不使用其中的 OAuth 令牌、绝不切换账号",
            showDivider: !d.prefs.managers.isEmpty
          ) {
            HStack(spacing: 8) {
              TextField("账号别名（如 小号）", text: $managerAlias)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: scaled(13, factor: uiScale)))
                .frame(width: 158)
              Button("选择快照…") {
                guard let safeAlias = LocalConfig.sanitizeAlias(managerAlias) else {
                  d.note = "别名不能包含邮箱、凭据或控制字符（最多 64 字）"
                  return
                }
                if let url = chooseURL(
                  at: d.home.appendingPathComponent(".antigravity_tools/accounts"))
                {
                  guard (try? AdditionalQuota.manager(url, alias: safeAlias)) != nil else {
                    d.note = "快照格式、账号或授权状态异常"
                    return
                  }
                  d.prefs.managers[url] = safeAlias
                  managerAlias = ""
                  Task { await d.scan() }
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(managerAlias.trimmingCharacters(in: .whitespaces).isEmpty)
            }
          }

          if !d.prefs.managers.isEmpty {
            let sortedURLs = d.prefs.managers.keys.sorted { $0.path < $1.path }
            ForEach(Array(sortedURLs.enumerated()), id: \.element) { idx, url in
              SettingsRow(
                title: d.prefs.managers[url] ?? "AGY 快照",
                subtitle: url.path,
                led: .ok,
                showDivider: idx < sortedURLs.count - 1
              ) {
                Button("移除") {
                  d.prefs.managers[url] = nil
                  Task {
                    await d.scan()
                    await d.save()
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
              }
            }
          }
          }
        }
        }

        // 6. Local History Retention & Archiving
        SettingsGroupCard(title: "本地历史保留与清理") {
          let period = RetentionPeriod(rawValue: d.prefs.retentionDays) ?? .days180
          BadgePill(text: period.label, tone: period == .forever ? .teal : .neutral)
        } content: {
          SettingsRow(
            title: "本地 SQLite 历史保留周期",
            subtitle: "定期归档清理超出保留天数的本地统计记录，减小磁盘占用；原始 Agent 会话文件绝不被改动"
          ) {
            Picker(
              "保留周期",
              selection: Binding<RetentionPeriod>(
                get: { RetentionPeriod(rawValue: d.prefs.retentionDays) ?? .days180 },
                set: { newPeriod in
                  d.prefs.retentionDays = newPeriod.rawValue
                  Task { await d.save() }
                }
              )
            ) {
              ForEach(RetentionPeriod.allCases) { p in
                Text(p.label).tag(p)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: scaled(300, factor: uiScale))
          }

          SettingsRow(
            title: "过期记录清理与备份归档",
            subtitle: d.lastPrunedCount > 0
              ? "上次已清理 \(d.lastPrunedCount) 条过期记录 · 建议重大清理前先导出 SQLite 备份"
              : "仅清理本机统计库中的过期记录，建议清理前可先导出 SQLite 备份",
            showDivider: false
          ) {
            HStack(spacing: 8) {
              Button {
                Task { await d.pruneExpiredHistory(manual: true) }
              } label: {
                Label("立即清理过期记录", systemImage: "trash.slash")
                  .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(d.prefs.retentionDays == 0)

              Button {
                if let dest = chooseBackupDestination() {
                  Task {
                    do {
                      try await d.exportBackup(to: dest)
                      d.note = "数据库备份已导出至 \(dest.lastPathComponent)"
                    } catch {
                      d.note = (error as? LocalizedError)?.errorDescription ?? "导出备份失败，请确认本地统计库已创建"
                    }
                  }
                }
              } label: {
                Label("导出备份", systemImage: "arrow.down.doc")
                  .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            }
          }
        }

        // 7. Model Pricing Table & Public FX Auto-Sync
        SettingsGroupCard(title: "公开模型价格表与汇率自动同步（百万 Token）") {
          HStack(spacing: 8) {
            Button {
              withAnimation(.easeInOut(duration: 0.16)) {
                showPriceEditor.toggle()
              }
            } label: {
              Label(showPriceEditor ? "收起编辑" : "新增 / 覆写价格", systemImage: "plus")
                .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button {
              d.resetBuiltinPrices()
              d.note = "已恢复全部默认价格"
            } label: {
              Label("恢复全部默认", systemImage: "arrow.counterclockwise")
                .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(d.prefs.prices.isEmpty)
          }
        } content: {
          SettingsRow(
            title: "自动同步公开价格与汇率（LiteLLM + 央行汇率）",
            subtitle: {
              if let sp = d.syncedPricing {
                return "上次同步：\(sp.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(sp.pricingSource) / \(sp.rateSource)"
              }
              return "开启后定时拉取 LiteLLM 公开模型单价与央行 USD→CNY 汇率，仅用于本地费用估算"
            }(),
            led: d.syncedPricing != nil ? .ok : (d.prefs.autoSyncPricingAndFX ? .warn : .inactive)
          ) {
            HStack(spacing: 10) {
              Button {
                Task { await d.syncRemotePricingAndRate(manual: true) }
              } label: {
                HStack(spacing: 5) {
                  if d.syncingPricing {
                    ProgressView().controlSize(.mini)
                  } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                      .font(.system(size: scaled(11.5, factor: uiScale)))
                  }
                  Text(d.syncingPricing ? "同步中…" : "立即同步")
                    .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(d.syncingPricing)

              Toggle("", isOn: $state.prefs.autoSyncPricingAndFX)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
          }

          SettingsRow(
            title: "当前 USD → CNY 换算汇率",
            subtitle: "优先使用最近一次同步的公开央行汇率；离线或关闭自动同步时使用下方备用汇率"
          ) {
            HStack(spacing: 10) {
              BadgePill(
                text: String(format: "当前 1 USD = ¥%.2f", d.activeUsdToCnyRate),
                icon: "yensign.circle",
                tone: .blue)
              HStack(spacing: 6) {
                Text("离线备用")
                  .font(.system(size: scaled(11.5, factor: uiScale)))
                  .foregroundStyle(AppTheme.textSecondary)
                TextField(
                  "7.20",
                  value: $state.prefs.manualUsdToCnyRate,
                  format: .number.precision(.fractionLength(2))
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: scaled(12.5, factor: uiScale), design: .monospaced))
                .frame(width: 72)
              }
            }
          }

          if showPriceEditor {
            VStack(alignment: .leading, spacing: 10) {
              HStack(spacing: 10) {
                TextField("模型名称（如 gpt-5.3-codex）", text: $editingPrice.model)
                  .textFieldStyle(.roundedBorder)
                  .font(.system(size: scaled(13, factor: uiScale)))
                Picker("币种", selection: $editingPrice.currency) {
                  Text("USD").tag("USD")
                  Text("CNY").tag("CNY")
                }
                .labelsHidden()
                .frame(width: 86)
                DatePicker("生效", selection: $editingPrice.date, displayedComponents: .date)
                  .labelsHidden()
              }
              HStack(spacing: 10) {
                priceNumberField("普通输入", value: $editingPrice.input)
                priceNumberField("缓存读取", value: $editingPrice.read)
                priceNumberField("缓存写入", value: $editingPrice.write)
                priceNumberField("输出", value: $editingPrice.output)
                Spacer()
                Button("保存覆盖") {
                  var custom = editingPrice
                  custom.isBuiltin = false
                  custom.model = custom.model.trimmingCharacters(in: .whitespacesAndNewlines)
                  d.prefs.prices.removeAll {
                    $0.model.caseInsensitiveCompare(custom.model) == .orderedSame
                  }
                  d.prefs.prices.append(custom)
                  d.recomputeAnalyticsFromMemory()
                  editingPrice = Price()
                  showPriceEditor = false
                  d.note = "已保存自定义模型覆盖价格：\(custom.model)"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(
                  editingPrice.model.trimmingCharacters(in: .whitespaces).isEmpty
                    || [editingPrice.input, editingPrice.read, editingPrice.write, editingPrice.output]
                      .contains { !$0.isFinite || $0 < 0 }
                )
              }
            }
            .padding(14)
            .background(AppTheme.surfaceSecondary.opacity(0.6))
            Rectangle().fill(AppTheme.border).frame(height: 1)
          }

          let pricingResult = filteredPricingRows
          let list = pricingResult.displayed

          // Pricing Filter & Search Bar (Eliminates 247-row lag on tab switch)
          VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
              Picker("模型显示范围", selection: $state.prefs.showAllPricingModels) {
                Text("仅显示已使用模型").tag(false)
                Text("显示全部公开模型").tag(true)
              }
              .labelsHidden()
              .pickerStyle(.segmented)
              .frame(width: scaled(288, factor: uiScale))

              BadgePill(
                text: "显示 \(list.count) / 共 \(pricingResult.totalCount) 个模型",
                tone: d.prefs.showAllPricingModels ? .blue : .teal,
                compact: true)

              Spacer(minLength: 4)

              if !d.prefs.showAllPricingModels {
                Text(
                  pricingResult.usedCount > 0
                    ? "含历史已用模型与自定义覆盖"
                    : "暂无历史记录，默认展示前 10 条常用模型"
                )
                .font(.system(size: scaled(11.5, factor: uiScale)))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(1)
              }
            }

            if d.prefs.showAllPricingModels {
              HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                  .font(.system(size: scaled(12, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
                TextField("搜索公开模型名称（如 gpt-5 / claude / gemini / deepseek…）", text: $priceSearch)
                  .textFieldStyle(.plain)
                  .font(.system(size: scaled(12.5, factor: uiScale)))
                if !priceSearch.isEmpty {
                  Button {
                    priceSearch = ""
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                      .font(.system(size: scaled(12.5, factor: uiScale)))
                      .foregroundStyle(AppTheme.textTertiary)
                  }
                  .buttonStyle(.plain)
                  .help("清空搜索")
                }
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 6.5)
              .background(AppTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(AppTheme.border, lineWidth: 0.8)
              )
            }
          }
          .padding(.horizontal, 15)
          .padding(.vertical, 10)
          .background(AppTheme.surfaceSecondary.opacity(0.35))

          Rectangle().fill(AppTheme.borderSoft).frame(height: 1)

          let wSource = scaled(102, factor: uiScale)
          let wPrice = scaled(82, factor: uiScale)
          let wAction = scaled(98, factor: uiScale)

          // Pricing Table Header
          HStack(spacing: 8) {
            Text("模型").frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            Text("来源").frame(width: wSource, alignment: .leading)
            Text("输入").frame(width: wPrice, alignment: .trailing)
            Text("缓存读取").frame(width: wPrice, alignment: .trailing)
            Text("缓存写入").frame(width: wPrice, alignment: .trailing)
            Text("输出").frame(width: wPrice, alignment: .trailing)
            Text("操作").frame(width: wAction, alignment: .trailing)
          }
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textTertiary)
          .padding(.horizontal, 15)
          .padding(.vertical, 8.5)

          Rectangle().fill(AppTheme.border).frame(height: 1)

          let customKeys = Set(
            d.prefs.prices.map { $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
          )
          let syncedKeys = Set(
            (d.syncedPricing?.prices ?? []).map {
              $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
          )

          if list.isEmpty {
            Text("未找到匹配「\(priceSearch)」的模型价格，可点击上方「新增 / 覆写价格」手动添加。")
              .font(.system(size: scaled(12.5, factor: uiScale)))
              .foregroundStyle(AppTheme.textTertiary)
              .frame(maxWidth: .infinity, alignment: .center)
              .padding(.vertical, 20)
          } else {
            LazyVStack(spacing: 0) {
              ForEach(Array(list.enumerated()), id: \.element.id) { idx, p in
                let key = p.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isCustom = customKeys.contains(key)
                let isSynced = !isCustom && d.prefs.autoSyncPricingAndFX && syncedKeys.contains(key)
                let sym = p.currency.uppercased() == "CNY" ? "¥" : "$"
                HStack(spacing: 8) {
                  Text(p.model)
                    .font(.system(size: scaled(13, factor: uiScale), weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                    .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                  Group {
                    if isCustom {
                      BadgePill(text: "自定义覆盖", tone: .amber, compact: true)
                    } else if isSynced {
                      BadgePill(text: "LiteLLM 公开", tone: .blue, compact: true)
                    } else {
                      BadgePill(text: "内置默认", tone: .neutral, compact: true)
                    }
                  }
                  .frame(width: wSource, alignment: .leading)

                  Text(String(format: "%@%.2f", sym, p.input))
                    .frame(width: wPrice, alignment: .trailing)
                  Text(String(format: "%@%.3f", sym, p.read))
                    .foregroundStyle(AppTheme.greenText)
                    .frame(width: wPrice, alignment: .trailing)
                  Text(p.write > 0 ? String(format: "%@%.2f", sym, p.write) : "—")
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: wPrice, alignment: .trailing)
                  Text(String(format: "%@%.2f", sym, p.output))
                    .frame(width: wPrice, alignment: .trailing)

                  HStack(spacing: 8) {
                    Button(isCustom ? "编辑" : "覆写") {
                      editingPrice = p
                      editingPrice.id = UUID()
                      editingPrice.isBuiltin = false
                      showPriceEditor = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: scaled(12, factor: uiScale), weight: .medium))

                    if isCustom {
                      Button("删除") {
                        d.prefs.prices.removeAll {
                          $0.id == p.id
                            || $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
                        }
                        d.recomputeAnalyticsFromMemory()
                      }
                      .buttonStyle(.link)
                      .foregroundStyle(AppTheme.redText)
                      .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                    }
                  }
                  .frame(width: wAction, alignment: .trailing)
                }
                .font(.system(size: scaled(13, factor: uiScale)).monospacedDigit())
                .padding(.horizontal, 15)
                .padding(.vertical, 8.5)
                .background(idx % 2 == 1 ? AppTheme.surfaceSecondary.opacity(0.35) : Color.clear)

                if idx < list.count - 1 {
                  Rectangle().fill(AppTheme.borderSoft).frame(height: 0.75).padding(.leading, 15)
                }
              }
            }
          }
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .task {
      let enabled = await Task.detached(priority: .utility) {
        SMAppService.mainApp.status == .enabled
      }.value
      launchAtLogin = enabled
    }
  }

  private var privacyTrustCard: some View {
    HStack(alignment: .top, spacing: 13) {
      ZStack {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(AppTheme.greenSoft)
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(AppTheme.green.opacity(0.35), lineWidth: 1)
          )
        Image(systemName: "checkmark.shield.fill")
          .font(.system(size: scaled(18, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.greenText)
      }
      .frame(width: scaled(38, factor: uiScale), height: scaled(38, factor: uiScale))

      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 7) {
          Text("100% 本地只读 · 数据隐私与安全声明")
            .font(.system(size: scaled(15, factor: uiScale), weight: .bold))
            .foregroundStyle(AppTheme.textPrimary)
          BadgePill(text: "100% 本地只读", tone: .green)
          BadgePill(text: "零云端上传", tone: .teal)
          BadgePill(text: "零遥测", tone: .neutral)
        }

        Text(
          "所有统计与会话计量 100% 保留在本机 SQLite，零云端上传、零遥测，绝不接管或修改任何 Agent / CLI / CC Switch 配置。Chrome Cookie 仅在内存中用于向 Google 官方接口查询 Gemini 网页额度，绝不落盘、不写入数据库、不进入日志。"
        )
        .font(.system(size: scaled(13, factor: uiScale)))
        .foregroundStyle(AppTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .lineSpacing(3)

        HStack(spacing: 10) {
          Button {
            d.openDatabaseFolder()
          } label: {
            Label("打开本地数据目录", systemImage: "folder")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)

          Button {
            if let dest = chooseBackupDestination() {
              Task {
                do {
                  try await d.exportBackup(to: dest)
                  d.note = "数据库备份已导出至 \(dest.lastPathComponent)"
                } catch {
                  d.note = (error as? LocalizedError)?.errorDescription ?? "导出备份失败，请确认本地统计库已创建"
                }
              }
            }
          } label: {
            Label("导出数据库备份", systemImage: "arrow.down.doc")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)

          Button {
            Task { await d.clearLocalCache() }
          } label: {
            Label("清理本地额度缓存", systemImage: "trash")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }
        .padding(.top, 2)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppTheme.trustGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(AppTheme.trustBorder, lineWidth: 1)
    )
  }

  @ViewBuilder
  private func intervalPicker(for id: String) -> some View {
    @Bindable var state = d
    switch id {
    case "codex":
      Picker("Codex 轮询间隔", selection: $state.prefs.codexIntervalMinutes) {
        ForEach([2, 5, 10, 15, 30, 60], id: \.self) { m in
          Text("每 \(m) 分钟").tag(m)
        }
      }
      .labelsHidden()
      .frame(width: scaled(108, factor: uiScale))

    case "claude":
      Picker("Claude Code 刷新间隔", selection: $state.prefs.claudeIntervalMinutes) {
        ForEach([2, 5, 10, 15, 30, 60], id: \.self) { m in
          Text("每 \(m) 分钟").tag(m)
        }
      }
      .labelsHidden()
      .frame(width: scaled(108, factor: uiScale))

    case "agy":
      Picker("AGY 轮询间隔", selection: $state.prefs.agyIntervalMinutes) {
        ForEach([5, 10, 15, 30, 60], id: \.self) { m in
          Text("每 \(m) 分钟").tag(m)
        }
      }
      .labelsHidden()
      .frame(width: scaled(108, factor: uiScale))

    default:
      Picker("DeepSeek 轮询间隔", selection: $state.prefs.deepseekIntervalMinutes) {
        ForEach([5, 15, 30, 60], id: \.self) { m in
          Text("每 \(m) 分钟").tag(m)
        }
      }
      .labelsHidden()
      .frame(width: scaled(108, factor: uiScale))
    }
  }

  private func priceNumberField(_ title: String, value: Binding<Double>) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(.system(size: scaled(11.5, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
      TextField("0", value: value, format: .number)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: scaled(13, factor: uiScale)))
        .frame(width: 88)
    }
  }
}

// MARK: - Sources View

struct SourcesView: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @State private var showAddAgySheet = false
  @State private var agySheetAlias = ""
  @State private var agySheetURL: URL? = nil
  @State private var showAddGeminiSheet = false
  @State private var geminiSheetSlot = 0
  @State private var showDeepSeekKeySheet = false
  @State private var deepSeekKeyInput = ""
  @State private var showRemoteSheet = false
  @State private var editingRemoteID: String? = nil
  @State private var remoteNameInput = ""
  @State private var remoteTargetInput = ""
  @State private var remoteIntervalInput = 5
  @State private var remoteDefaultAgyInput = ""
  @State private var remoteEnabledInput = true
  @State private var remoteAuthModeInput: RemoteAuthMode = .key
  @State private var remotePasswordInput = ""
  @State private var remoteHasSavedPassword = false
  @State private var remoteTesting = false
  @State private var remoteTestResult: RemoteSyncStatus? = nil
  @State private var remoteFormError: String? = nil

  var body: some View {
    @Bindable var state = d
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if !d.note.isEmpty {
          SurfaceCard(padding: 12, background: AppTheme.accentSoft, border: AppTheme.accent.opacity(0.3)) {
            HStack {
              Text(d.note).font(.system(size: scaled(13, factor: uiScale), weight: .medium))
              Spacer()
              Button("关闭") { d.note = "" }
                .buttonStyle(.link)
                .font(.system(size: scaled(12, factor: uiScale)))
            }
          }
        }

        // 0. Hidden modules banner in SourcesView so user can always restore in one click
        if !d.hiddenProviderLabels.isEmpty {
          SurfaceCard(padding: 11, background: AppTheme.surfaceSecondary, border: AppTheme.border) {
            HStack(spacing: 10) {
              Image(systemName: "eye.slash")
                .font(.system(size: scaled(13, factor: uiScale)))
                .foregroundStyle(AppTheme.textSecondary)
              Text("已全链路隐藏板块：\(d.hiddenProviderLabels.joined(separator: "、"))")
                .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
              Spacer()
              Button("前往设置管理") { d.section = .settings }
                .buttonStyle(.link)
                .font(.system(size: scaled(12, factor: uiScale)))
              Button("全部恢复") { d.prefs.hiddenProviders.removeAll() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
          }
        }

        // 0. Top Card: Auto Discovery & Third-Party Read-Only Fallback
        SettingsGroupCard(title: "自动发现与第三方只读降级") {
          HStack(spacing: 6) {
            BadgePill(
              text: d.prefs.enableThirdPartyFallback ? "只读降级已开启" : "纯原生模式",
              icon: d.prefs.enableThirdPartyFallback ? "shield.lefthalf.filled.badge.checkmark" : "lock.fill",
              tone: d.prefs.enableThirdPartyFallback ? .blue : .neutral)
          }
        } content: {
          SettingsRow(
            title: "自动发现本机配置（只读）",
            subtitle: d.discoveredConfigPath.map { "已发现：\($0)" }
              ?? "未发现 monitor.config.json，将自动扫描本机 Codex、Antigravity 与默认本地路径",
            led: d.prefs.autoDiscoverConfig
              ? (d.discoveredConfigPath != nil ? .ok : .warn)
              : .inactive
          ) {
            HStack(spacing: 10) {
              Button("重新检测") {
                Task { await d.redetectLocalConfig() }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)

              Toggle("", isOn: $state.prefs.autoDiscoverConfig)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
          }

          VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
              VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                  StatusLED(
                    state: fallbackLEDState(
                      enabled: d.prefs.enableThirdPartyFallback,
                      text: d.openCodexStatusText,
                      active: d.openCodexFallbackActive),
                    size: 7)
                  Text("第三方只读降级（OpenCodex / Manager / CC Switch）")
                    .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                }
                Text("原生不可用或未填 DeepSeek Key 时自动只读降级兜底，绝不修改原软件配置")
                  .font(.system(size: scaled(11.5, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
                  .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                  FallbackStatusChip(
                    name: "OpenCodex",
                    statusText: d.openCodexStatusText,
                    state: fallbackLEDState(
                      enabled: d.prefs.enableThirdPartyFallback,
                      text: d.openCodexStatusText,
                      active: d.openCodexFallbackActive)
                  )
                  FallbackStatusChip(
                    name: "CC Switch",
                    statusText: d.ccSwitchFallbackStatusText,
                    state: fallbackLEDState(
                      enabled: d.prefs.enableThirdPartyFallback,
                      text: d.ccSwitchFallbackStatusText)
                  )
                }
                .padding(.top, 2)
              }
              Spacer(minLength: 10)
              Toggle("", isOn: $state.prefs.enableThirdPartyFallback)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            Rectangle()
              .fill(AppTheme.borderSoft)
              .frame(height: 0.75)
              .padding(.leading, 15)
          }

          SettingsRow(
            title: "可选自动补充历史（OpenCodex / CC Switch）",
            subtitle: "开启后在扫描时只读补充缺失记录与耗时、状态、费用；关闭仅停止后续自动补充，已导入的历史记录会保留在本地库中",
            led: d.prefs.autoSupplementHistory
              ? fallbackLEDState(enabled: true, text: d.ccSwitchFallbackStatusText)
              : .inactive,
            showDivider: false
          ) {
            Toggle("", isOn: $state.prefs.autoSupplementHistory)
              .labelsHidden()
              .toggleStyle(.switch)
              .controlSize(.small)
          }
        }

        // 1. Native Read-only Local Session Scanning
        SettingsGroupCard(title: "原生会话扫描 · 只读采集") {
          Button {
            Task { await d.scan(force: true) }
          } label: {
            Label(d.scanning ? "正在扫描…" : "重新扫描全部", systemImage: "arrow.clockwise")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
          .disabled(d.scanning)
        } content: {
          let visibleScanSources: [(name: String, moduleKey: String)] = [
            ("Codex", "codex"),
            ("Claude Code", "claude"),
            ("Antigravity", "agy"),
          ].filter { d.isProviderVisible($0.moduleKey) }
          ForEach(visibleScanSources, id: \.name) { item in
            let name = item.name
            let files = d.report.counts[name] ?? 0
            let errs = d.report.errors[name] ?? 0
            let sub: String = {
              switch name {
              case "Codex": "扫描 ~/.codex/sessions 活动与归档 JSONL 会话"
              case "Claude Code": "扫描 ~/.claude/projects/**/*.jsonl 活动与子代理会话"
              default: "扫描 Antigravity 原生、CLI 及 T3 ACP 本地会话库"
              }
            }()
            SettingsRow(
              title: name,
              subtitle: sub,
              led: errs > 0 ? .warn : .ok
            ) {
              HStack(spacing: 8) {
                BadgePill(text: "\(files) 个文件", tone: .neutral)
                BadgePill(text: "\(errs) 个异常", tone: errs > 0 ? .amber : .green)
              }
            }
          }

          SettingsRow(
            title: "自定义扫描目录",
            subtitle: "递归只读扫描指定目录下的 .jsonl 与 .db 会话文件",
            showDivider: !d.prefs.folders.isEmpty
          ) {
            Button("添加会话目录…") {
              if let url = chooseURL(folder: true), !d.prefs.folders.contains(url) {
                d.prefs.folders.append(url)
                Task { await d.scan() }
              }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
          }

          ForEach(Array(d.prefs.folders.enumerated()), id: \.element) { idx, url in
            SettingsRow(
              title: url.lastPathComponent,
              subtitle: url.path,
              showDivider: idx < d.prefs.folders.count - 1
            ) {
              Button("移除") {
                d.prefs.folders.removeAll { $0 == url }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            }
          }
        }

        // 1.5 Remote SSH Read-only Usage Sync
        SettingsGroupCard(title: "远程机器只读同步 · SSH") {
          HStack(spacing: 8) {
            if !d.prefs.remoteHosts.isEmpty {
              Button {
                d.syncAllRemotes(manual: true)
              } label: {
                Label(
                  d.remoteSyncing.isEmpty ? "立即同步全部" : "正在同步…",
                  systemImage: "arrow.triangle.2.circlepath")
                  .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(!d.remoteSyncing.isEmpty)
            }
            Button {
              editingRemoteID = nil
              remoteNameInput = ""
              remoteTargetInput = ""
              remoteIntervalInput = 5
              remoteDefaultAgyInput = ""
              remoteEnabledInput = true
              remoteAuthModeInput = .key
              remotePasswordInput = ""
              remoteHasSavedPassword = false
              remoteTesting = false
              remoteTestResult = nil
              remoteFormError = nil
              showRemoteSheet = true
            } label: {
              Label("添加远程机器…", systemImage: "plus")
                .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
          }
        } content: {
          if d.prefs.remoteHosts.isEmpty {
            SettingsRow(
              title: "尚未配置远程机器",
              subtitle: "通过本机免密 SSH 单向只读拉取 WSL / Linux / 远程 Mac 的 Codex、Claude Code 与 AGY 会话日志；绝不拉取登录凭据或密钥，额度仍在本地查询。",
              led: .inactive,
              showDivider: false
            ) {
              BadgePill(text: "可选", tone: .neutral, compact: true)
            }
          } else {
            ForEach(Array(d.prefs.remoteHosts.enumerated()), id: \.element.id) { idx, host in
              let isSyncing = d.remoteSyncing.contains(host.id)
              let status = d.remoteStatuses[host.id]
              let indicator = remoteHostIndicator(host: host, syncing: isSyncing, status: status)
              VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 14) {
                  VStack(alignment: .leading, spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                      HStack(alignment: .center, spacing: 6) {
                        StatusLED(state: indicator.led, size: 7)
                        Text(host.name)
                          .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                          .foregroundStyle(AppTheme.textPrimary)
                          .lineLimit(1)
                        BadgePill(
                          text: "ssh: \(host.sshTarget)",
                          icon: "server.rack",
                          tone: .neutral,
                          compact: true)
                        BadgePill(text: indicator.badge, tone: indicator.tone, compact: true)
                        if let defAgy = host.defaultAgyAccount, !defAgy.isEmpty {
                          BadgePill(text: "AGY 默认: \(defAgy)", tone: .indigo, compact: true)
                        }
                      }
                      VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 6) {
                          StatusLED(state: indicator.led, size: 7)
                          Text(host.name)
                            .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                          BadgePill(text: indicator.badge, tone: indicator.tone, compact: true)
                        }
                        HStack(spacing: 6) {
                          BadgePill(
                            text: "ssh: \(host.sshTarget)",
                            icon: "server.rack",
                            tone: .neutral,
                            compact: true)
                          if let defAgy = host.defaultAgyAccount, !defAgy.isEmpty {
                            BadgePill(text: "AGY 默认: \(defAgy)", tone: .indigo, compact: true)
                          }
                        }
                      }
                    }

                    Text(indicator.subtitle)
                      .font(.system(size: scaled(11.5, factor: uiScale)))
                      .foregroundStyle(AppTheme.textTertiary)
                      .fixedSize(horizontal: false, vertical: true)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)

                  HStack(spacing: 8) {
                    if isSyncing {
                      ProgressView().controlSize(.small)
                    } else if let syncedAt = status?.syncedAt {
                      Text(syncedAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                        .foregroundStyle(AppTheme.textSecondary)
                    }
                    Button("同步") {
                      Task { await d.syncRemoteHost(host, manual: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!host.enabled || isSyncing)

                    Button("编辑") {
                      editingRemoteID = host.id
                      remoteNameInput = host.name
                      remoteTargetInput = host.sshTarget
                      remoteIntervalInput = host.intervalMinutes
                      remoteDefaultAgyInput = host.defaultAgyAccount ?? ""
                      remoteEnabledInput = host.enabled
                      remoteAuthModeInput = host.authMode
                      remotePasswordInput = ""
                      remoteHasSavedPassword = Vault.hasRemotePassword(hostId: host.id)
                      remoteTesting = false
                      remoteTestResult = nil
                      remoteFormError = nil
                      showRemoteSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Toggle(
                      "",
                      isOn: Binding(
                        get: { host.enabled },
                        set: { enabled in
                          var updated = host
                          updated.enabled = enabled
                          d.addOrUpdateRemoteHost(updated)
                        }
                      )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("启用 \(host.name) 远程同步")
                  }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 12)

                if idx < d.prefs.remoteHosts.count - 1 {
                  Rectangle()
                    .fill(AppTheme.borderSoft)
                    .frame(height: 0.75)
                    .padding(.leading, 15)
                }
              }
            }
          }
        }

        // 2. Live Quota Source Health & Direct Manual Add Entry Points
        SettingsGroupCard(title: "实时额度源健康状态与手动接入") {
          Button("立即刷新全部") { d.refresh(manual: true) }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        } content: {
          // 2.1 Codex
          if d.isProviderVisible("codex") {
          let codexQ = d.codexQuota
          let codexErr = d.errors["codex"]
          let codexLoading = d.active.contains("codex")
          sourceAccountRow(
            title: "Codex",
            subtitle: {
              let mode = "本机 codex CLI 官方登录 · 每 \(d.prefs.codexIntervalMinutes) 分钟轮询"
              if let codexErr { return "\(mode) · 异常：\(codexErr)" }
              return mode
            }(),
            led: codexLoading ? .warn : (codexErr != nil ? .error : (codexQ != nil ? .ok : .warn)),
            showDivider: d.isProviderVisible("claude") || d.isProviderVisible("agy")
              || d.isProviderVisible("gemini") || d.isProviderVisible("deepseek")
          ) {
            if let codexQ {
              if !codexQ.detail.isEmpty {
                BadgePill(text: codexQ.detail, icon: "person.crop.circle.fill", tone: .teal, compact: true)
              }
              let tag = codexQ.sourceTag?.isEmpty == false ? codexQ.sourceTag! : "实时 CLI"
              BadgePill(
                text: tag,
                tone: tag.contains("降级") ? .blue : .green,
                compact: true)
            } else {
              BadgePill(text: "尚未观测到账号", tone: .neutral, compact: true)
            }
          } trailing: {
            HStack(spacing: 8) {
              ProviderLogo(brand: .codex, size: scaled(15, factor: uiScale))
              if codexLoading {
                ProgressView().controlSize(.small)
              } else if let t = codexQ?.time {
                Text(t.formatted(date: .omitted, time: .shortened))
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textSecondary)
              }
              Button {
                d.setSource("codex", enabled: true)
                d.refresh(manual: true)
              } label: {
                Label("测试刷新", systemImage: "arrow.clockwise")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
          }

          // 2.1.5 Claude Code
          }
          if d.isProviderVisible("claude") {
          let claudeEnabled = d.prefs.sources.contains("claude")
          let claudeList = d.claudeAccountQuotas
          let claudeErr = d.errors["claude"]
          let claudeLoading = d.active.contains("claude")
          sourceAccountRow(
            title: "Claude Code",
            subtitle: {
              let base = "100% 本地只读 ~/.claude.json 用量缓存，零凭据、零外网请求 · 每 \(d.prefs.claudeIntervalMinutes) 分钟读取"
              if !claudeEnabled { return "已暂停读取 Claude Code 本地缓存 · 开启后自动只读解析 ~/.claude.json" }
              if let claudeErr { return "\(base) · 异常：\(claudeErr)" }
              return base
            }(),
            led: !claudeEnabled
              ? .inactive
              : (claudeLoading ? .warn : (claudeErr != nil ? .error : (!claudeList.isEmpty ? .ok : .warn))),
            showDivider: d.isProviderVisible("agy") || d.isProviderVisible("gemini")
              || d.isProviderVisible("deepseek")
          ) {
            if claudeList.isEmpty {
              BadgePill(
                text: claudeEnabled ? "等待 ~/.claude.json 缓存" : "已关闭",
                tone: .neutral, compact: true)
            } else {
              ForEach(Array(claudeList.enumerated()), id: \.element.id) { idx, acc in
                let label = acc.accountLabel?.isEmpty == false
                  ? acc.accountLabel!
                  : (acc.id == "claude" ? "主号" : "账号 \(idx + 1)")
                let tag = acc.sourceTag?.isEmpty == false ? acc.sourceTag! : ClaudeQuota.cacheTag
                let detailText = acc.detail.isEmpty ? "\(label) · \(tag)" : "\(acc.detail) · \(tag)"
                BadgePill(
                  text: detailText,
                  icon: "doc.text.fill",
                  tone: acc.isStale ? .amber : .coral,
                  compact: true)
              }
            }
          } trailing: {
            HStack(spacing: 8) {
              ProviderLogo(brand: .claude, size: scaled(15, factor: uiScale))
              if claudeLoading {
                ProgressView().controlSize(.small)
              } else if let t = claudeList.map(\.time).max() {
                Text(t.formatted(date: .omitted, time: .shortened))
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textSecondary)
              }
              Button {
                d.setSource("claude", enabled: true)
                d.refresh(manual: true)
              } label: {
                Label("刷新缓存", systemImage: "arrow.clockwise")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.small)

              Toggle(
                "",
                isOn: Binding(
                  get: { d.prefs.sources.contains("claude") },
                  set: { v in
                    d.setSource("claude", enabled: v)
                    Task {
                      await d.save()
                      if v { d.refresh(manual: false) }
                    }
                  }
                )
              )
              .labelsHidden()
              .toggleStyle(.switch)
              .controlSize(.small)
              .accessibilityLabel("启用 Claude Code 本地额度缓存")
            }
          }

          // 2.2 Antigravity
          }
          if d.isProviderVisible("agy") {
          let agyEnabled = d.prefs.sources.contains("agy")
          let agyList = d.agyAccountQuotas
          let agyErr = d.errors["agy"]
          let agyLoading = d.active.contains("agy")
          let t3Count = agyList.filter { $0.sourceTag == T3AgyQuota.tag }.count
          let t3Indicator = t3StatusIndicator(
            enabled: d.prefs.t3AgyLive,
            agyEnabled: agyEnabled,
            loading: agyLoading,
            status: d.t3Status,
            error: agyErr,
            liveCount: t3Count
          )
          sourceAccountRow(
            title: "Antigravity",
            subtitle: agySourceSubtitle(
              agyEnabled: agyEnabled,
              agyList: agyList,
              agyErr: agyErr,
              agyLoading: agyLoading
            ),
            led: !agyEnabled
              ? .inactive
              : (agyLoading
                ? .warn
                : (agyErr != nil
                  ? .error
                  : (d.prefs.t3AgyLive && t3Indicator.led == .warn
                    ? .warn
                    : (!agyList.isEmpty ? .ok : .warn)))),
            showDivider: false,
            bottomPadding: 8
          ) {
            if agyList.isEmpty {
              BadgePill(text: "等待观测账号", tone: .neutral, compact: true)
            } else {
              ForEach(Array(agyList.enumerated()), id: \.element.id) { idx, acc in
                let accName = sourcesAgyLabel(acc, index: idx)
                let srcTag = sourcesAgyTag(acc)
                let isLive = srcTag.contains("CLI") || srcTag.contains("实时")
                BadgePill(
                  text: "\(accName) · \(srcTag)",
                  icon: isLive ? "checkmark.circle.fill" : "person.crop.circle.fill",
                  tone: isLive ? .green : .indigo,
                  compact: true)
              }
            }
          } trailing: {
            HStack(spacing: 8) {
              ProviderLogo(brand: .agy, size: scaled(15, factor: uiScale))
              if agyLoading {
                ProgressView().controlSize(.small)
              } else if let t = agyList.map(\.time).max() {
                Text(t.formatted(date: .omitted, time: .shortened))
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textSecondary)
              }
              Button {
                agySheetAlias = ""
                agySheetURL = nil
                showAddAgySheet = true
              } label: {
                Label("添加小号快照", systemImage: "person.badge.plus")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
            }
          }

          VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
              VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                  HStack(alignment: .center, spacing: 6) {
                    StatusLED(state: t3Indicator.led, size: 6.5)
                    Text("T3 多账号实时额度")
                      .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
                      .foregroundStyle(AppTheme.textPrimary)
                      .lineLimit(1)
                    BadgePill(text: t3Indicator.badge, tone: t3Indicator.tone, compact: true)
                  }
                  VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                      StatusLED(state: t3Indicator.led, size: 6.5)
                      Text("T3 多账号实时额度")
                        .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    }
                    BadgePill(text: t3Indicator.badge, tone: t3Indicator.tone, compact: true)
                  }
                }
                Text("按账号匹配 T3 登录。刷新时临时复制登录文件，由官方 agy CLI 查询额度，可能触发续期。查询后删除副本，不写回 T3。")
                  .font(.system(size: scaled(11.5, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .frame(maxWidth: .infinity, alignment: .leading)

              Toggle("", isOn: $state.prefs.t3AgyLive)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("T3 多账号实时额度")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9.5)
            .background(
              AppTheme.surfaceSecondary.opacity(0.55),
              in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
            )
            .padding(.horizontal, 15)
            .padding(.bottom, 12)

            if d.isProviderVisible("gemini") || d.isProviderVisible("deepseek") {
              Rectangle()
                .fill(AppTheme.borderSoft)
                .frame(height: 0.75)
                .padding(.leading, 15)
            }
          }
          }

          // 2.3 Gemini Web
          if d.isProviderVisible("gemini") {
          let geminiList = d.geminiWebQuotas
          let webIds = d.enabled.filter { $0.hasPrefix("web-") }
          let geminiErr = webIds.compactMap { d.errors[$0] }.first
          let geminiLoading = webIds.contains { d.active.contains($0) }
          let observedSlots = Set(geminiList.compactMap { q -> Int? in
            guard q.id.hasPrefix("web-") else { return nil }
            return Int(q.id.dropFirst(4))
          })
          let pendingSlots = d.prefs.slots.sorted().filter { !observedSlots.contains($0) }
          sourceAccountRow(
            title: "Gemini 网页",
            subtitle: {
              let base =
                "当前模式：\(d.prefs.geminiMode.label)（支持 Chrome 自动 / 手动 Cookie / WebKit）· 已观测 \(geminiList.count) 个账号"
              if let geminiErr { return "\(base) · 异常：\(geminiErr)" }
              return base
            }(),
            led: geminiLoading ? .warn : (geminiErr != nil ? .error : (!geminiList.isEmpty ? .ok : .warn)),
            showDivider: d.isProviderVisible("deepseek")
          ) {
            if geminiList.isEmpty && pendingSlots.isEmpty {
              BadgePill(text: "尚未添加账号槽位", tone: .neutral, compact: true)
            } else {
              ForEach(Array(geminiList.enumerated()), id: \.element.id) { idx, acc in
                BadgePill(
                  text: sourcesGeminiBadgeText(acc, index: idx),
                  icon: "globe",
                  tone: .blue,
                  compact: true)
              }
              ForEach(pendingSlots, id: \.self) { slot in
                BadgePill(
                  text: "槽位 /u/\(slot) · 等待刷新",
                  icon: "clock",
                  tone: .neutral,
                  compact: true)
              }
            }
          } trailing: {
            HStack(spacing: 8) {
              ProviderLogo(brand: .gemini, size: scaled(15, factor: uiScale))
              Menu {
                ForEach(GeminiWebMode.allCases) { mode in
                  Button {
                    d.prefs.geminiMode = mode
                    Task { await d.save() }
                    d.refresh(manual: true)
                  } label: {
                    HStack {
                      Text(mode.label)
                      if d.prefs.geminiMode == mode { Image(systemName: "checkmark") }
                    }
                  }
                }
              } label: {
                Text(d.prefs.geminiMode.label)
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.blueText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 4)
                  .background(AppTheme.blueSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
              }
              .menuStyle(.borderlessButton)
              .menuIndicator(.visible)
              .fixedSize()

              Button {
                let nextSlot = (0...9).first { !d.prefs.slots.contains($0) } ?? 0
                geminiSheetSlot = nextSlot
                showAddGeminiSheet = true
              } label: {
                Label("添加账号槽位", systemImage: "plus.circle")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold))
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
            }
          }

          // 2.4 DeepSeek
          }
          if d.isProviderVisible("deepseek") {
          let dsQ = d.deepSeekQuota
          let dsErr = d.errors["deepseek"]
          let dsLoading = d.active.contains("deepseek")
          sourceAccountRow(
            title: "DeepSeek",
            subtitle: {
              let base = "API Key 直连 / OpenCodex 降级 · 每 \(d.prefs.deepseekIntervalMinutes) 分钟查询余额"
              if let dsErr { return "\(base) · 异常：\(dsErr)" }
              return base
            }(),
            led: dsLoading ? .warn : (dsErr != nil ? .error : (dsQ != nil ? .ok : .inactive)),
            showDivider: false
          ) {
            if let dsQ {
              let info = DeepSeekBalanceInfo.parse(dsQ.detail)
              let tag = dsQ.sourceTag?.isEmpty == false ? dsQ.sourceTag! : "Keychain"
              BadgePill(
                text: tag,
                icon: tag.contains("降级") ? "arrow.triangle.branch" : "key.fill",
                tone: tag.contains("降级") ? .blue : .teal,
                compact: true)
              BadgePill(
                text: "\(info.primaryAmount) · \(info.isAvailable ? "余额充足" : "余额不足")",
                tone: info.isAvailable ? .green : .amber,
                compact: true)
            } else {
              BadgePill(
                text: d.prefs.sources.contains("deepseek") ? "Keychain · 等待刷新" : "未配置 Key",
                tone: .neutral,
                compact: true)
            }
          } trailing: {
            HStack(spacing: 8) {
              ProviderLogo(brand: .deepseek, size: scaled(15, factor: uiScale))
              if dsLoading {
                ProgressView().controlSize(.small)
              } else if let t = dsQ?.time {
                Text(t.formatted(date: .omitted, time: .shortened))
                  .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textSecondary)
              }
              Button {
                deepSeekKeyInput = ""
                showDeepSeekKeySheet = true
              } label: {
                Label("配置 API Key", systemImage: "key")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
          }
          }
          if !d.isProviderVisible("codex") && !d.isProviderVisible("claude")
            && !d.isProviderVisible("agy") && !d.isProviderVisible("gemini")
            && !d.isProviderVisible("deepseek")
          {
            SettingsRow(
              title: "已隐藏全部板块",
              subtitle: "在「设置 → 板块全链路展示」重新勾选任意供应商即可恢复显示与刷新",
              led: .inactive,
              showDivider: false
            ) {
              Button("全部恢复") { d.prefs.hiddenProviders.removeAll() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
          }
        }

        // 3. Optional Legacy Compatibility
        SettingsGroupCard(title: "旧面板兼容与归属推断 · 可选") {
          EmptyView()
        } content: {
          SettingsRow(
            title: "Gemini 网页额度快照 (.cache/gemini-web-quota.json)",
            subtitle: d.prefs.cachedWeb?.path ?? "只读加载旧面板导出的网页额度缓存快照，不会启动旧服务"
          ) {
            if d.prefs.cachedWeb != nil {
              Button("关闭快照") {
                d.prefs.cachedWeb = nil
                Task {
                  await d.scan()
                  await d.save()
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            } else {
              Button("选择快照…") {
                if let u = chooseURL() {
                  d.prefs.cachedWeb = u
                  Task { await d.scan() }
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            }
          }

          SettingsRow(
            title: "账号推断映射 (monitor.config.json)",
            subtitle: d.prefs.mapping != nil
              ? "已推断 \(d.hints.count) 个会话 · \(d.prefs.mapping!.path)"
              : "按邮箱哈希与别名只读核对 T3 ACP 登录日志，冲突保留未知",
            showDivider: false
          ) {
            if d.prefs.mapping != nil {
              Button("关闭推断") {
                d.prefs.mapping = nil
                d.hints = [:]
                Task { await d.reload() }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            } else {
              Button("选择配置…") {
                if let u = chooseURL() {
                  d.prefs.mapping = u
                  Task { await d.scan(force: true) }
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
            }
          }
        }

        // 4. Optional History Import (Read-Only Preview -> Confirm Commit)
        SettingsGroupCard(title: "历史记录补充导入 · 可选") {
          if d.importing { ProgressView().controlSize(.small) }
        } content: {
          SettingsRow(
            title: "只读预览后写入本机 SQLite",
            subtitle: "仅补充统计元数据，按来源事件 ID 去重，不覆盖已有原生计量。建议在原生扫描完成后执行。",
            showDivider: d.preview != nil
          ) {
            HStack(spacing: 8) {
              Button("OpenCodex JSONL…") {
                if let u = chooseURL(at: d.home.appendingPathComponent(".opencodex")) {
                  Task { await d.loadHistory(oc: u, cc: nil) }
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(d.importing || d.scanning)

              Button("CC Switch SQLite…") {
                if let u = chooseURL(at: d.home.appendingPathComponent(".cc-switch")) {
                  Task { await d.loadHistory(oc: nil, cc: u) }
                }
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)
              .disabled(d.importing || d.scanning)
            }
          }

          if let preview = d.preview {
            SettingsRow(
              title: "导入预览结果",
              subtitle: preview.summary,
              led: .ok,
              showDivider: false
            ) {
              HStack(spacing: 8) {
                Button("取消") {
                  d.history = []
                  d.preview = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(d.importing)

                Button("确认导入并补充") {
                  Task { await d.commit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(d.importing || preview.inserted + preview.linked == 0)
              }
            }
          }
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .sheet(isPresented: $showAddAgySheet) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 9) {
          ProviderLogo(brand: .agy, size: scaled(18, factor: uiScale), boxed: true)
          VStack(alignment: .leading, spacing: 2) {
            Text("添加 Antigravity 小号快照")
              .font(.system(size: scaled(15.5, factor: uiScale), weight: .bold))
            Text("只读读取 Manager 账号 JSON 中的额度字段，绝不触碰 OAuth 令牌")
              .font(.system(size: scaled(12, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
          }
        }

        TextField("账号别名（如 小号 / 工作号）", text: $agySheetAlias)
          .textFieldStyle(.roundedBorder)
          .font(.system(size: scaled(13, factor: uiScale)))

        HStack(spacing: 8) {
          Text(agySheetURL?.path ?? "尚未选择账号 JSON 文件")
            .font(.system(size: scaled(12, factor: uiScale), design: .monospaced))
            .foregroundStyle(agySheetURL == nil ? AppTheme.textTertiary : AppTheme.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          Button("选择文件…") {
            agySheetURL = chooseURL(
              at: d.home.appendingPathComponent(".antigravity_tools/accounts"))
          }
          .buttonStyle(.bordered)
        }

        HStack {
          Spacer()
          Button("取消") { showAddAgySheet = false }
            .keyboardShortcut(.cancelAction)
          Button("确认添加") {
            guard let safeAlias = LocalConfig.sanitizeAlias(agySheetAlias) else {
              d.note = "别名不能包含邮箱、凭据或控制字符（最多 64 字）"
              return
            }
            guard let url = agySheetURL else { return }
            guard (try? AdditionalQuota.manager(url, alias: safeAlias)) != nil else {
              d.note = "快照格式、账号或授权状态异常"
              return
            }
            d.prefs.managers[url] = safeAlias
            showAddAgySheet = false
            Task {
              await d.scan()
              await d.save()
            }
            d.note = "已添加 Antigravity 小号快照：\(safeAlias)"
          }
          .buttonStyle(.borderedProminent)
          .disabled(
            agySheetAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || agySheetURL == nil
          )
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(width: scaled(440, factor: uiScale))
      .environment(\.uiScaleFactor, uiScale)
    }
    .sheet(isPresented: $showRemoteSheet) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 9) {
          Image(systemName: "server.rack")
            .font(.system(size: scaled(16, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.tealText)
            .frame(width: scaled(32, factor: uiScale), height: scaled(32, factor: uiScale))
            .background(AppTheme.tealSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          VStack(alignment: .leading, spacing: 2) {
            Text(editingRemoteID == nil ? "添加远程机器（SSH 只读同步）" : "编辑远程机器")
              .font(.system(size: scaled(15.5, factor: uiScale), weight: .bold))
            Text("单向增量拉取远端 Codex、Claude Code 与 AGY 会话日志，绝不拉取登录凭据")
              .font(.system(size: scaled(12, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
          }
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("显示名称")
            .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
          TextField("例如：Linux 开发机 / 远程 WSL", text: $remoteNameInput)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: scaled(13, factor: uiScale)))
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("SSH 目标（~/.ssh/config 别名或 user@host）")
            .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
          TextField("例如：devbox 或 user@192.0.2.10", text: $remoteTargetInput)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: scaled(13, factor: uiScale), design: .monospaced))
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("认证方式")
            .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
            .foregroundStyle(AppTheme.textSecondary)
          Picker("认证方式", selection: $remoteAuthModeInput) {
            ForEach(RemoteAuthMode.allCases) { mode in
              Text(mode.label).tag(mode)
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
        }

        if remoteAuthModeInput == .password {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text("SSH 登录密码（仅存入本机钥匙串 Keychain）")
                .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
              Spacer()
              if remoteHasSavedPassword {
                BadgePill(text: "已存钥匙串", icon: "key.fill", tone: .green, compact: true)
              }
            }
            SecureField(
              remoteHasSavedPassword ? "留空保持已保存密码不变，输入则更新" : "输入 SSH 密码",
              text: $remotePasswordInput
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: scaled(13, factor: uiScale)))
          }
        }

        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 6) {
            Text("同步间隔")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textSecondary)
            Picker("同步间隔", selection: $remoteIntervalInput) {
              ForEach([2, 5, 10, 15, 30], id: \.self) { m in
                Text("每 \(m) 分钟").tag(m)
              }
            }
            .labelsHidden()
            .frame(width: scaled(118, factor: uiScale))
          }

          VStack(alignment: .leading, spacing: 6) {
            Text("默认 AGY 账号（可选兜底）")
              .font(.system(size: scaled(12, factor: uiScale), weight: .medium))
              .foregroundStyle(AppTheme.textSecondary)
            TextField("留空按 T3 日志自动推断", text: $remoteDefaultAgyInput)
              .textFieldStyle(.roundedBorder)
              .font(.system(size: scaled(13, factor: uiScale)))
          }
        }

        Text(
          remoteAuthModeInput == .password
            ? "仅单向只读同步 ~/.codex、~/.claude/projects、~/.gemini 与 ~/.t3 下的会话及归属日志。密码仅存于 macOS 钥匙串，通过临时 SSH_ASKPASS 传递并用完即删，仍严格校验 ~/.ssh/known_hosts 主机指纹。"
            : "仅单向只读同步 ~/.codex、~/.claude/projects、~/.gemini 与 ~/.t3 下的会话及归属日志，使用系统免密 SSH（BatchMode=yes）。远端离线时自动保留本地已统计数据。"
        )
        .font(.system(size: scaled(11.5, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
        .fixedSize(horizontal: false, vertical: true)

        if let test = remoteTestResult {
          HStack(spacing: 7) {
            StatusLED(state: test.ok ? .ok : (test.offline ? .warn : .error), size: 7)
            Text(test.message)
              .font(.system(size: scaled(12, factor: uiScale)))
              .foregroundStyle(test.ok ? AppTheme.greenText : (test.offline ? AppTheme.amberText : AppTheme.redText))
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            (test.ok ? AppTheme.greenSoft : (test.offline ? AppTheme.amberSoft : AppTheme.redSoft)),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }

        if let remoteFormError {
          Text(remoteFormError)
            .font(.system(size: scaled(12, factor: uiScale)))
            .foregroundStyle(AppTheme.redText)
        }

        HStack {
          if let editID = editingRemoteID {
            Button("移除机器", role: .destructive) {
              d.removeRemoteHost(id: editID)
              showRemoteSheet = false
            }
            .buttonStyle(.bordered)
          }
          Button {
            remoteFormError = nil
            guard let target = RemoteHostConfig.validTarget(remoteTargetInput) else {
              remoteFormError = "SSH 目标格式无效（仅支持别名或 user@host，不能含空格或参数）"
              return
            }
            let probeHost = RemoteHostConfig(
              id: editingRemoteID ?? "probe-temp",
              name: RemoteHostConfig.validName(remoteNameInput) ?? target,
              sshTarget: target,
              enabled: true,
              intervalMinutes: remoteIntervalInput,
              defaultAgyAccount: nil,
              authMode: remoteAuthModeInput)
            if remoteAuthModeInput == .password && remotePasswordInput.isEmpty && !remoteHasSavedPassword {
              remoteFormError = "请先输入 SSH 密码再测试连接"
              return
            }
            remoteTesting = true
            remoteTestResult = nil
            let pwOverride = remotePasswordInput.isEmpty ? nil : remotePasswordInput
            Task {
              let result = await d.testRemoteHost(probeHost, passwordOverride: pwOverride)
              remoteTesting = false
              remoteTestResult = result
            }
          } label: {
            if remoteTesting {
              HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("测试中…")
              }
            } else {
              Text("测试连接")
            }
          }
          .buttonStyle(.bordered)
          .disabled(remoteTesting)

          Spacer()
          Button("取消") { showRemoteSheet = false }
            .keyboardShortcut(.cancelAction)
          Button(editingRemoteID == nil ? "添加并同步" : "保存") {
            guard let name = RemoteHostConfig.validName(remoteNameInput) else {
              remoteFormError = "请输入有效的显示名称（1–48 字，不含控制字符）"
              return
            }
            guard let target = RemoteHostConfig.validTarget(remoteTargetInput) else {
              remoteFormError = "SSH 目标格式无效（仅支持别名或 user@host，不能含空格或参数）"
              return
            }
            if remoteAuthModeInput == .password && remotePasswordInput.isEmpty && !remoteHasSavedPassword {
              remoteFormError = "密码认证模式需要输入 SSH 密码"
              return
            }
            let trimmedDefault = remoteDefaultAgyInput.trimmingCharacters(in: .whitespacesAndNewlines)
            var safeDefault: String? = nil
            if !trimmedDefault.isEmpty {
              guard let validAlias = LocalConfig.sanitizeAlias(trimmedDefault) else {
                remoteFormError = "默认 AGY 账号别名不能包含邮箱、凭据或控制字符"
                return
              }
              safeDefault = validAlias
            }
            let hostId = editingRemoteID ?? UUID().uuidString
            if remoteAuthModeInput == .password {
              if !remotePasswordInput.isEmpty {
                do {
                  try Vault.saveRemotePassword(remotePasswordInput, hostId: hostId)
                } catch {
                  remoteFormError = "无法将密码写入本机钥匙串，请检查系统钥匙串权限"
                  return
                }
              }
            } else {
              Vault.deleteRemotePassword(hostId: hostId)
            }
            let config = RemoteHostConfig(
              id: hostId,
              name: name,
              sshTarget: target,
              enabled: remoteEnabledInput,
              intervalMinutes: remoteIntervalInput,
              defaultAgyAccount: safeDefault,
              authMode: remoteAuthModeInput)
            d.addOrUpdateRemoteHost(config)
            showRemoteSheet = false
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(width: scaled(460, factor: uiScale))
      .environment(\.uiScaleFactor, uiScale)
    }
    .sheet(isPresented: $showAddGeminiSheet) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 9) {
          ProviderLogo(brand: .gemini, size: scaled(18, factor: uiScale), boxed: true)
          VStack(alignment: .leading, spacing: 2) {
            Text("添加 Gemini 网页账号槽位")
              .font(.system(size: scaled(15.5, factor: uiScale), weight: .bold))
            Text("对应 Google 多账号序号 /u/0、/u/1…，当前模式：\(d.prefs.geminiMode.label)")
              .font(.system(size: scaled(12, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
          }
        }

        HStack {
          Text("账号槽位序号")
            .font(.system(size: scaled(13, factor: uiScale), weight: .medium))
          Spacer()
          Stepper("/u/\(geminiSheetSlot)", value: $geminiSheetSlot, in: 0...9)
            .monospacedDigit()
        }

        HStack {
          if d.prefs.geminiMode == .webKitFallback {
            Button("WebKit 登录核对…") { WebLogin.shared.login(geminiSheetSlot) }
              .buttonStyle(.bordered)
          }
          Spacer()
          Button("取消") { showAddGeminiSheet = false }
            .keyboardShortcut(.cancelAction)
          Button("启用槽位") {
            d.setSlot(geminiSheetSlot, enabled: true)
            d.refresh(manual: true)
            Task { await d.save() }
            showAddGeminiSheet = false
            d.note = "已启用 Gemini 网页账号槽位 /u/\(geminiSheetSlot)"
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(width: scaled(420, factor: uiScale))
      .environment(\.uiScaleFactor, uiScale)
    }
    .sheet(isPresented: $showDeepSeekKeySheet) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 9) {
          ProviderLogo(brand: .deepseek, size: scaled(18, factor: uiScale), boxed: true)
          VStack(alignment: .leading, spacing: 2) {
            Text("配置 DeepSeek API Key")
              .font(.system(size: scaled(15.5, factor: uiScale), weight: .bold))
            Text("仅加密存储于 macOS 系统钥匙串（Keychain），绝不写入明文配置文件")
              .font(.system(size: scaled(12, factor: uiScale)))
              .foregroundStyle(AppTheme.textSecondary)
          }
        }

        SecureField("sk-…", text: $deepSeekKeyInput)
          .textFieldStyle(.roundedBorder)
          .font(.system(size: scaled(13, factor: uiScale)))

        HStack {
          Button("前往设置页") {
            showDeepSeekKeySheet = false
            d.section = .settings
          }
          .buttonStyle(.link)
          Spacer()
          Button("取消") { showDeepSeekKeySheet = false }
            .keyboardShortcut(.cancelAction)
          Button("保存并启用") {
            do {
              try Vault.save(deepSeekKeyInput)
              d.setSource("deepseek", enabled: true)
              d.refresh(manual: true)
              Task { await d.save() }
              showDeepSeekKeySheet = false
              d.note = "DeepSeek API Key 已保存至钥匙串"
            } catch {
              d.note = "钥匙串保存失败"
            }
          }
          .buttonStyle(.borderedProminent)
          .disabled(deepSeekKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(width: scaled(420, factor: uiScale))
      .environment(\.uiScaleFactor, uiScale)
    }
  }

  private func sourceAccountRow<Chips: View, Trailing: View>(
    title: String,
    subtitle: String,
    led: StatusLED.State,
    showDivider: Bool = true,
    bottomPadding: CGFloat = 12,
    @ViewBuilder chips: () -> Chips,
    @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    VStack(spacing: 0) {
      HStack(alignment: .center, spacing: 14) {
        VStack(alignment: .leading, spacing: 5.5) {
          HStack(spacing: 7) {
            StatusLED(state: led, size: 7)
            Text(title)
              .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
              .foregroundStyle(AppTheme.textPrimary)
          }
          Text(subtitle)
            .font(.system(size: scaled(11.5, factor: uiScale)))
            .foregroundStyle(AppTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
          WrappingHStack(spacing: 6, rowSpacing: 5) {
            chips()
          }
          .padding(.top, 1)
        }
        Spacer(minLength: 10)
        trailing()
      }
      .padding(.horizontal, 15)
      .padding(.top, 12)
      .padding(.bottom, bottomPadding)

      if showDivider {
        Rectangle()
          .fill(AppTheme.borderSoft)
          .frame(height: 0.75)
          .padding(.leading, 15)
      }
    }
  }

  private func agySourceSubtitle(
    agyEnabled: Bool,
    agyList: [Quota],
    agyErr: String?,
    agyLoading: Bool
  ) -> String {
    guard agyEnabled else {
      return "Antigravity 额度轮询已暂停，可在「设置」中重新开启"
    }
    if d.prefs.t3AgyLive {
      if agyLoading { return "正在查询已匹配的 T3 账号…" }
      if let agyErr { return agyErr }
      switch d.t3Status {
      case .waiting: return "等待刷新 T3 账号额度"
      case .unmatched: return "未匹配到 T3 登录，使用独立 agy CLI。请检查账号配置和自动发现设置"
      case .partial(let names), .failed(let names): return "未能刷新：\(names.joined(separator: "、"))。请检查 T3 登录和账号映射"
      case .ready: return "按 T3 登录身份分别查询，每 \(d.prefs.agyIntervalMinutes) 分钟刷新"
      }
    }
    let base: String
    if agyList.count > 1 {
      base = "已自动接入 \(agyList.count) 个账号，无需重复添加；如需额外小号可点右侧添加"
    } else if agyList.count == 1 {
      base = "已接入 1 个账号（当前号用 agy CLI）；如需额外小号可点右侧添加"
    } else {
      base = "当前号用 agy CLI，小号通过 Manager 账号 JSON 补充"
    }
    if let agyErr { return "\(base) · 异常：\(agyErr)" }
    return base
  }

  private func remoteHostIndicator(
    host: RemoteHostConfig,
    syncing: Bool,
    status: RemoteSyncStatus?
  ) -> (led: StatusLED.State, badge: String, tone: BadgeTone, subtitle: String) {
    guard host.enabled else {
      return (.inactive, "已暂停", .neutral, "同步已关闭；已采集的历史消耗仍保留在本地统计库中")
    }
    if syncing {
      return (.warn, "同步中", .blue, "正在通过 SSH 只读拉取远端会话日志…")
    }
    guard let status else {
      return (.inactive, "等待同步", .neutral, "每 \(host.intervalMinutes) 分钟自动只读同步一次，也可点击右侧立即同步")
    }
    if status.ok {
      return (
        .ok,
        status.fileCount > 0 ? "\(status.fileCount) 个文件" : "已连接",
        .green,
        "\(status.message) · 每 \(host.intervalMinutes) 分钟增量拉取"
      )
    }
    if status.offline {
      return (.warn, "离线", .amber, status.message)
    }
    return (.error, "同步异常", .red, status.message)
  }

  private func t3StatusIndicator(
    enabled: Bool,
    agyEnabled: Bool,
    loading: Bool,
    status: Dashboard.T3Status,
    error: String?,
    liveCount: Int
  ) -> (led: StatusLED.State, badge: String, tone: BadgeTone) {
    guard enabled else { return (.inactive, "默认关闭", .neutral) }
    guard agyEnabled else { return (.inactive, "AGY 已暂停", .neutral) }
    if loading { return (.warn, "刷新中", .blue) }
    if error != nil { return (.error, "查询失败", .red) }
    switch status {
    case .unmatched: return (.warn, "未匹配 · 使用 CLI", .amber)
    case .partial: return (.warn, "部分失败", .amber)
    case .failed: return (.error, "查询失败", .red)
    case .ready: return (.ok, "已刷新 \(liveCount) 个账号", .green)
    case .waiting: return (.warn, "等待刷新", .blue)
    }
  }

  private func sourcesAgyLabel(_ quota: Quota, index: Int) -> String {
    if let label = quota.accountLabel, !label.isEmpty { return label }
    if quota.id == "agy" { return "主号" }
    if quota.id.hasPrefix("manager-") {
      let prefix = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces)
      if let prefix, !prefix.isEmpty { return prefix }
    }
    return "账号 \(index + 1)"
  }

  private func sourcesAgyTag(_ quota: Quota) -> String {
    if let tag = quota.sourceTag, !tag.isEmpty { return tag }
    return quota.id.hasPrefix("manager-") ? "AM 快照" : "实时 CLI"
  }

  private func sourcesGeminiBadgeText(_ quota: Quota, index: Int) -> String {
    let name: String = {
      if let label = quota.accountLabel, !label.isEmpty { return label }
      let first = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? ""
      if !first.isEmpty {
        if first == "账号槽位 0" { return "主号" }
        if first == "账号槽位 1" { return "小号" }
        return first
      }
      return index == 0 ? "主号" : "小号 \(index)"
    }()
    if quota.id.hasPrefix("web-") {
      return "\(name) · /u/\(quota.id.dropFirst(4))"
    }
    if quota.id.hasPrefix("cache-") {
      return "\(name) · Web 快照"
    }
    return name
  }
}
