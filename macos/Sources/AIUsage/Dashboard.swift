import SwiftUI
import WidgetKit

#if !MONOLITHIC
  import UsageCore
#endif

struct Snapshot: Codable {
  let quotas: [Quota]
  let count: Int
  let input: Int
  let date: Date
  var threshold: Double = 15.0

  enum CodingKeys: String, CodingKey {
    case quotas, count, input, date, threshold
  }

  init(quotas: [Quota], count: Int, input: Int, date: Date, threshold: Double = 15.0) {
    self.quotas = quotas
    self.count = count
    self.input = input
    self.date = date
    self.threshold = threshold
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    quotas = try c.decode([Quota].self, forKey: .quotas)
    count = try c.decode(Int.self, forKey: .count)
    input = try c.decode(Int.self, forKey: .input)
    date = try c.decode(Date.self, forKey: .date)
    threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 15.0
  }
}
struct Preferences: Codable {
  var sources: Set<String> = ["codex", "agy", "claude"]
  var selected = "codex", window = "", menuMode = 1
  var used = false, alerts = false, threshold = 15.0
  var slots: Set<Int> = []
  var folders: [URL] = []
  var managers: [URL: String] = [:]
  var prices: [Price] = []
  var cachedWeb: URL?
  var mapping: URL?
  var bindings: [String: String] = [:]
  var menuProviders: [String] = ["codex", "agy", "web"]
  var menuDisplayMode: MenuBarDisplayMode = .multiProvider
  var geminiMode: GeminiWebMode = .chromeAuto
  var geminiChromeProfile: String = "Default"
  var autoDiscoverConfig: Bool = true
  var showQuotaRail: Bool = true
  var activeAgyAccount: String = ""
  var activeClaudeAccount: String = ""
  var customConfigPath: URL? = nil
  var pageSize: Int = 50
  var seededConfig: String?
  var claudeAutoSeeded: Bool = false
  var appearance: String = "system"
  var uiScale: UIScale = .standard
  var t3AgyLive = false
  var enableThirdPartyFallback: Bool = true
  var autoSupplementHistory: Bool = false
  var displayCurrency: DisplayCurrency = .usd
  var manualUsdToCnyRate: Double = 7.20
  var autoSyncPricingAndFX: Bool = true
  var retentionDays: Int = 180
  var popoverShowAllAgyAccounts: Bool = false
  var codexIntervalMinutes: Int = 5
  var claudeIntervalMinutes: Int = 5
  var agyIntervalMinutes: Int = 10
  var deepseekIntervalMinutes: Int = 15
  var geminiWebIntervalMinutes: Int = 30
  var showAllPricingModels: Bool = false
  var remoteHosts: [RemoteHostConfig] = []
  var hiddenProviders: Set<String> = []
  var hiddenTimelineRowIds: Set<String> = []
  var hideTimelineAgyClaudePool: Bool = false
  var timelineWeeklySpan: QuotaWindowSpan = .twoWeeks
  var timelineFiveHourSpan: QuotaWindowSpan = .threeDays

  enum CodingKeys: String, CodingKey {
    case sources, selected, window, menuMode, used, alerts, threshold, slots, folders, managers,
      prices, cachedWeb, mapping, bindings, menuProviders, menuDisplayMode, geminiMode,
      geminiChromeProfile, autoDiscoverConfig, showQuotaRail, activeAgyAccount, activeClaudeAccount,
      customConfigPath, pageSize, appearance, seededConfig, claudeAutoSeeded, uiScale, t3AgyLive,
      enableThirdPartyFallback, autoSupplementHistory, displayCurrency, manualUsdToCnyRate,
      autoSyncPricingAndFX, retentionDays, popoverShowAllAgyAccounts, codexIntervalMinutes,
      claudeIntervalMinutes, agyIntervalMinutes, deepseekIntervalMinutes, geminiWebIntervalMinutes,
      showAllPricingModels, remoteHosts, hiddenProviders, hiddenTimelineRowIds,
      hideTimelineAgyClaudePool, timelineWeeklySpan, timelineFiveHourSpan
  }

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    sources = try c.decodeIfPresent(Set<String>.self, forKey: .sources) ?? ["codex", "agy", "claude"]
    selected = try c.decodeIfPresent(String.self, forKey: .selected) ?? "codex"
    window = try c.decodeIfPresent(String.self, forKey: .window) ?? ""
    menuMode = try c.decodeIfPresent(Int.self, forKey: .menuMode) ?? 1
    used = try c.decodeIfPresent(Bool.self, forKey: .used) ?? false
    alerts = try c.decodeIfPresent(Bool.self, forKey: .alerts) ?? false
    threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 15.0
    slots = try c.decodeIfPresent(Set<Int>.self, forKey: .slots) ?? []
    folders = try c.decodeIfPresent([URL].self, forKey: .folders) ?? []
    managers = try c.decodeIfPresent([URL: String].self, forKey: .managers) ?? [:]
    prices = try c.decodeIfPresent([Price].self, forKey: .prices) ?? []
    cachedWeb = try c.decodeIfPresent(URL.self, forKey: .cachedWeb)
    mapping = try c.decodeIfPresent(URL.self, forKey: .mapping)
    bindings = try c.decodeIfPresent([String: String].self, forKey: .bindings) ?? [:]
    menuProviders =
      try c.decodeIfPresent([String].self, forKey: .menuProviders) ?? ["codex", "agy", "web"]
    menuDisplayMode =
      try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuDisplayMode) ?? .multiProvider
    let decodedMode = try c.decodeIfPresent(GeminiWebMode.self, forKey: .geminiMode)
    // Safe V0.3 migration: legacy configs with active WebKit slots keep WebKit mode until user switches.
    geminiMode = decodedMode ?? (slots.isEmpty ? .chromeAuto : .webKitFallback)
    geminiChromeProfile =
      try c.decodeIfPresent(String.self, forKey: .geminiChromeProfile) ?? "Default"
    autoDiscoverConfig = try c.decodeIfPresent(Bool.self, forKey: .autoDiscoverConfig) ?? true
    showQuotaRail = try c.decodeIfPresent(Bool.self, forKey: .showQuotaRail) ?? true
    activeAgyAccount = try c.decodeIfPresent(String.self, forKey: .activeAgyAccount) ?? ""
    activeClaudeAccount = try c.decodeIfPresent(String.self, forKey: .activeClaudeAccount) ?? ""
    customConfigPath = try c.decodeIfPresent(URL.self, forKey: .customConfigPath)
    pageSize = try c.decodeIfPresent(Int.self, forKey: .pageSize) ?? 50
    seededConfig = try c.decodeIfPresent(String.self, forKey: .seededConfig)
    claudeAutoSeeded = try c.decodeIfPresent(Bool.self, forKey: .claudeAutoSeeded) ?? false
    appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "system"
    uiScale = try c.decodeIfPresent(UIScale.self, forKey: .uiScale) ?? .standard
    t3AgyLive = try c.decodeIfPresent(Bool.self, forKey: .t3AgyLive) ?? false
    enableThirdPartyFallback =
      try c.decodeIfPresent(Bool.self, forKey: .enableThirdPartyFallback) ?? true
    autoSupplementHistory =
      try c.decodeIfPresent(Bool.self, forKey: .autoSupplementHistory) ?? false
    displayCurrency =
      try c.decodeIfPresent(DisplayCurrency.self, forKey: .displayCurrency) ?? .usd
    manualUsdToCnyRate =
      try c.decodeIfPresent(Double.self, forKey: .manualUsdToCnyRate) ?? 7.20
    autoSyncPricingAndFX =
      try c.decodeIfPresent(Bool.self, forKey: .autoSyncPricingAndFX) ?? true
    retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 180
    popoverShowAllAgyAccounts =
      try c.decodeIfPresent(Bool.self, forKey: .popoverShowAllAgyAccounts) ?? false
    codexIntervalMinutes =
      max(2, try c.decodeIfPresent(Int.self, forKey: .codexIntervalMinutes) ?? 5)
    claudeIntervalMinutes =
      max(2, try c.decodeIfPresent(Int.self, forKey: .claudeIntervalMinutes) ?? 5)
    agyIntervalMinutes =
      max(5, try c.decodeIfPresent(Int.self, forKey: .agyIntervalMinutes) ?? 10)
    deepseekIntervalMinutes =
      max(5, try c.decodeIfPresent(Int.self, forKey: .deepseekIntervalMinutes) ?? 15)
    geminiWebIntervalMinutes =
      max(10, try c.decodeIfPresent(Int.self, forKey: .geminiWebIntervalMinutes) ?? 30)
    showAllPricingModels =
      try c.decodeIfPresent(Bool.self, forKey: .showAllPricingModels) ?? false
    remoteHosts = try c.decodeIfPresent([RemoteHostConfig].self, forKey: .remoteHosts) ?? []
    hiddenProviders = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenProviders) ?? []
    hiddenTimelineRowIds =
      try c.decodeIfPresent(Set<String>.self, forKey: .hiddenTimelineRowIds) ?? []
    hideTimelineAgyClaudePool =
      try c.decodeIfPresent(Bool.self, forKey: .hideTimelineAgyClaudePool) ?? false
    let decodedWeeklySpan = try c.decodeIfPresent(QuotaWindowSpan.self, forKey: .timelineWeeklySpan)
    timelineWeeklySpan =
      (decodedWeeklySpan?.scale == .weekly ? decodedWeeklySpan : nil) ?? .twoWeeks
    let decodedFiveHourSpan = try c.decodeIfPresent(
      QuotaWindowSpan.self, forKey: .timelineFiveHourSpan)
    timelineFiveHourSpan =
      (decodedFiveHourSpan?.scale == .fiveHour ? decodedFiveHourSpan : nil) ?? .threeDays
  }
}
enum SectionID: String, CaseIterable, Identifiable {
  case home = "总览"
  case quota = "额度"
  case timeline = "额度窗口"
  case forecast = "额度预测"
  case analysis = "用量分析"
  case requests = "请求记录"
  case speed = "性能"
  case sources = "数据来源"
  case settings = "设置"
  var id: Self { self }
  var icon: String {
    switch self {
    case .home: "square.grid.2x2"
    case .quota: "gauge.with.dots.needle.67percent"
    case .timeline: "calendar.day.timeline.left"
    case .forecast: "chart.line.downtrend.xyaxis"
    case .analysis: "chart.bar.xaxis"
    case .requests: "list.bullet.rectangle"
    case .speed: "speedometer"
    case .sources: "externaldrive"
    case .settings: "gearshape"
    }
  }
}
@MainActor @Observable final class Dashboard {
  let home = FileManager.default.homeDirectoryForCurrentUser
  let store: Store?
  private let persistsPreferences: Bool
  var prefs: Preferences {
    didSet {
      let fallbackChanged = oldValue.enableThirdPartyFallback != prefs.enableThirdPartyFallback
      let supplementChanged = oldValue.autoSupplementHistory != prefs.autoSupplementHistory
      let t3Changed = oldValue.t3AgyLive != prefs.t3AgyLive
      if t3Changed || fallbackChanged || oldValue.sources.contains("agy") != prefs.sources.contains("agy") {
        resetT3()
        if t3Changed && started { Task { await save(); refresh(manual: false) } }
      }
      if fallbackChanged {
        poolTask?.cancel()
        poolTask = nil
        openCodexFallbackActive = false
        openCodexStatusText = prefs.enableThirdPartyFallback ? "待检测" : "已关闭"
        ccSwitchFallbackStatusText = openCodexStatusText
        for id in ["codex", "deepseek", "agy"] {
          attempts[id] = nil
          active.remove(id)
          blocked.remove(id)
          failures[id] = nil
          errors[id] = nil
        }
        if !prefs.enableThirdPartyFallback {
          snapshots.removeAll()
          rawSnapshots = nil
          quotas.removeAll(where: Self.isFallback)
        }
      }
      if oldValue.autoSyncPricingAndFX != prefs.autoSyncPricingAndFX {
        if store != nil {
          Task { await reload() }
        } else {
          recomputeAnalyticsFromMemory()
        }
        if started && prefs.autoSyncPricingAndFX
          && Date().timeIntervalSince(syncedPricing?.updatedAt ?? .distantPast) > 7 * 86400
        {
          lastAutoPricingAttempt = Date()
          Task { await syncRemotePricingAndRate(manual: false) }
        }
      }
      if oldValue.sources.contains("deepseek") != prefs.sources.contains("deepseek") {
        attempts["deepseek"] = nil
        active.remove("deepseek")
      }
      if oldValue.sources.contains("claude") != prefs.sources.contains("claude") {
        claudeGeneration &+= 1
        attempts["claude"] = nil
        active.remove("claude")
        if !prefs.sources.contains("claude") { rawClaudeSnapshots = nil }
      }
      let hiddenChanged = oldValue.hiddenProviders != prefs.hiddenProviders
      if hiddenChanged {
        let newlyHidden = prefs.hiddenProviders.subtracting(oldValue.hiddenProviders)
        if newlyHidden.contains("agy") { resetT3() }
        if newlyHidden.contains("claude") {
          claudeGeneration &+= 1
          rawClaudeSnapshots = nil
        }
        for key in newlyHidden {
          let idsToClear: [String] =
            key == "gemini"
            ? Set(attempts.keys).union(active).union(errors.keys).filter { $0.hasPrefix("web-") }
            : [key]
          for id in idsToClear {
            attempts[id] = nil
            active.remove(id)
            errors[id] = nil
            failures[id] = nil
            blocked.remove(id)
          }
        }
        if !provider.isEmpty && excludedEventProviders.contains(provider) {
          provider = ""
          account = ""
          model = ""
        }
        ensureSelection()
      }
      guard persistsPreferences else {
        if hiddenChanged { recomputeAnalyticsFromMemory() }
        return
      }
      if started && hiddenChanged {
        let newlyShown = oldValue.hiddenProviders.subtracting(prefs.hiddenProviders)
        publish()
        Task {
          await reload()
          if !newlyShown.isEmpty { refresh(manual: false) }
        }
      }
      if started && (fallbackChanged || supplementChanged) {
        publish()
        Task {
          if fallbackChanged && !prefs.enableThirdPartyFallback { await save() }
          await scan()
          if fallbackChanged && prefs.enableThirdPartyFallback { refresh(manual: false) }
        }
      }
      if started
        && (oldValue.autoDiscoverConfig != prefs.autoDiscoverConfig
          || oldValue.customConfigPath != prefs.customConfigPath)
      {
        Task { await redetectLocalConfig() }
      }
      let modeChanged = oldValue.geminiMode != prefs.geminiMode
      let profileChanged = oldValue.geminiChromeProfile != prefs.geminiChromeProfile
      if oldValue.sources != prefs.sources || oldValue.slots != prefs.slots
        || modeChanged || profileChanged
      {
        if modeChanged || profileChanged || prefs.slots.isEmpty {
          Task { await ChromeKeyCache.shared.clear() }
        }
        if modeChanged || profileChanged {
          quotas.removeAll { $0.id.hasPrefix("web-") }
          Task { await save() }
        }
        for id in Set(attempts.keys).union(active).union(errors.keys).union(failures.keys).union(
          blocked)
        where !enabled.contains(id) || ((modeChanged || profileChanged) && id.hasPrefix("web-")) {
          active.remove(id)
          attempts[id] = nil
          errors[id] = nil
          failures[id] = nil
          blocked.remove(id)
        }
        WebLogin.shared.configure(mode: prefs.geminiMode, slots: prefs.slots)
        ensureSelection()
        publish()
      } else if oldValue.threshold != prefs.threshold || oldValue.selected != prefs.selected {
        publish()
      }
      if let d = try? JSONEncoder().encode(prefs) {
        UserDefaults.standard.set(d, forKey: "settings")
      }
    }
  }
  var section: SectionID? = .home
  private let attribution = Attribution.Index()
  var hints = [String: String]()
  var quotas: [Quota] = []
  var active = Set<String>()
  var errors = [String: String]()
  var attempts = [String: Date]()
  var report = Scan()
  var scanning = false
  var lastScan: Date?
  var scanError = ""
  var events: [Event] = []
  var today: [Event] = []
  var range = 7
  var timeRange: TimeRange = .day7
  var start = Calendar.current.startOfDay(for: Date())
  var end = Date()
  var provider = ""
  var model = ""
  var account = ""
  var hostFilter = ""
  var availableHosts: [String] = []
  var remoteStatuses = [String: RemoteSyncStatus]()
  var remoteSyncing = Set<String>()
  var quotaForecasts = [String: [QuotaBucketForecast]]()
  var activityProfiles = [String: UsageActivityProfile]()
  @ObservationIgnored private var forecastHistoryCache = [String: [QuotaHistorySample]]()
  @ObservationIgnored private var forecastRevision: UInt64 = 0
  @ObservationIgnored private var remoteAttempts = [String: Date]()
  private let dataDirectory: URL
  var sortKey: RequestSortKey = .time
  var sortAscending = false
  var page = 0
  var isMainWindowOpen = false
  var isPopoverOpen = false
  @ObservationIgnored private var trimTask: Task<Void, Never>?
  var todaySummary = Summary([])
  var todayProviders: [String: Summary] = [:]
  var todayPerf: [PerformanceRow] = []
  var rangeSummary = Summary([])
  var modelBreakdowns: [ModelBreakdown] = []
  var trendPoints: [TrendPoint] = []
  var performanceRows: [PerformanceRow] = []
  var requestsPage = RequestsPage()
  var availableAccounts: [String] = []
  var availableModels: [String] = []
  var usedModelNames: Set<String> = []
  var discoveredConfigPath: String? = nil
  var hasManualGeminiCookie = false
  var openCodexFallbackActive = false
  var openCodexStatusText = "未启用"
  var ccSwitchFallbackStatusText = "未启用"
  var syncedPricing: RemotePricingSnapshot? = nil
  var syncingPricing = false
  var lastPrunedCount = 0
  @ObservationIgnored private var lastPruneDate = Date.distantPast
  @ObservationIgnored private var lastAutoPricingAttempt = Date.distantPast
  @ObservationIgnored private var pruning = false
  var history: [Event] = []
  var preview: ImportReport?
  var note = ""
  var importing = false
  var now = Date()
  private var watching = FileWatcher()
  private var debounce: Task<Void, Never>?
  private var started = false
  enum T3Status {
    case waiting, unmatched, ready, partial([String]), failed([String])
  }
  var t3Status: T3Status = .waiting
  @ObservationIgnored private var agyTask: Task<Void, Never>?
  private func resetT3() {
    agyTask?.cancel()
    agyTask = nil
    attempts["agy"] = nil
    active.remove("agy")
    blocked.remove("agy")
    errors["agy"] = nil
    failures["agy"] = nil
    t3Status = .waiting
    quotas.removeAll { $0.sourceTag == T3AgyQuota.tag }
  }
  private var failures = [String: Int]()
  private var blocked = Set<String>()
  private var revision = 0
  @ObservationIgnored private var watched = Set<String>()
  @ObservationIgnored private var config: LocalConfig?
  @ObservationIgnored private var webSnapshots = [Quota]()
  @ObservationIgnored private var rawSnapshots: [Quota]?
  @ObservationIgnored private var rawClaudeSnapshots: [Quota]?
  @ObservationIgnored private var claudeGeneration: UInt64 = 0
  @ObservationIgnored private var snapshots = [Quota]()
  @ObservationIgnored private var cachedSortedEvents = [Event]()
  @ObservationIgnored private var lastRollingReload = Date.distantPast
  @ObservationIgnored private var cacheGeneration: UInt64 = 0
  @ObservationIgnored private var filterTask: Task<Void, Never>?
  @ObservationIgnored private var pageTask: Task<Void, Never>?
  @ObservationIgnored private var filterRevision: UInt64 = 0
  @ObservationIgnored private var pageRevision: UInt64 = 0

  @ObservationIgnored private var poolTask: Task<OpenCodexFallback?, Never>?
  @ObservationIgnored private var historyStamps = [URL: [FileStamp]]()

  nonisolated private static func isClaude(_ q: Quota) -> Bool {
    q.id == "claude" || q.id.hasPrefix("claude-")
  }

  nonisolated private static func isLiveAGY(_ q: Quota) -> Bool {
    isAGY(q) && (q.id == "agy" || q.sourceTag == "实时 CLI" || q.sourceTag == T3AgyQuota.tag)
  }

  nonisolated private static func isFallback(_ q: Quota) -> Bool {
    q.sourceTag == OpenCodexFallback.tag || (isAGY(q) && !isLiveAGY(q))
  }

  private var geminiScopePrefix: String {
    let profile = prefs.geminiMode == .chromeAuto ? prefs.geminiChromeProfile : "-"
    return "\(prefs.geminiMode.rawValue):\(profile):"
  }
  private func ensureSelection() {
    if !visible.contains(where: { $0.id == prefs.selected }), let first = visible.first {
      prefs.selected = first.id
      prefs.window = ""
    }
  }
  private func discover() {
    config =
      prefs.autoDiscoverConfig
      ? LocalConfig.discover(home: home, custom: prefs.customConfigPath) : nil
    discoveredConfigPath = config?.url?.path
    var updated = prefs
    var changed = false
    if let config, let path = discoveredConfigPath, updated.seededConfig != path {
      updated.seededConfig = path
      if let profile = config.profile { updated.geminiChromeProfile = profile }
      // Respect existing WebKit consent: only seed Chrome slots automatically when user is not
      // on a migrated WebKit config and monitor.config.json explicitly enabled Chrome mode.
      if updated.geminiMode == .chromeAuto, config.mode == .chromeAuto, updated.slots.isEmpty {
        updated.slots.formUnion(config.slots.keys)
      }
      changed = true
    }
    if !updated.claudeAutoSeeded {
      let fm = FileManager.default
      let hasClaudeConfig = !(config?.claudeAccounts.isEmpty ?? true)
      let hasClaudeLocal =
        fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)
        || fm.fileExists(atPath: home.appendingPathComponent(".claude/projects").path)
      if hasClaudeConfig || hasClaudeLocal {
        updated.sources.insert("claude")
        updated.claudeAutoSeeded = true
        changed = true
      }
    }
    if changed { prefs = updated }
  }
  static let allProviderModules:
    [(key: String, label: String, shortLabel: String, brand: ProviderBrand, eventProvider: String?)] = [
      ("codex", "Codex", "Codex", .codex, "Codex"),
      ("claude", "Claude Code", "Claude", .claude, "Claude Code"),
      ("agy", "Antigravity", "AGY", .agy, "Antigravity"),
      ("gemini", "Gemini 网页", "Gemini", .gemini, nil),
      ("deepseek", "DeepSeek", "DeepSeek", .deepseek, "DeepSeek"),
    ]

  func isProviderVisible(_ key: String) -> Bool {
    let normalized = key == "web" ? "gemini" : key
    return !prefs.hiddenProviders.contains(normalized)
  }

  func setProviderVisible(_ key: String, _ visible: Bool) {
    let normalized = key == "web" ? "gemini" : key
    if visible {
      prefs.hiddenProviders.remove(normalized)
    } else {
      prefs.hiddenProviders.insert(normalized)
    }
  }

  func isTimelineRowHidden(_ row: QuotaWindowRow) -> Bool {
    prefs.hiddenTimelineRowIds.contains(row.id)
      || (prefs.hideTimelineAgyClaudePool && row.isAgyClaudePool)
  }

  func setTimelineRowVisible(
    _ row: QuotaWindowRow, visible: Bool, allRows: [QuotaWindowRow]
  ) {
    if visible {
      if prefs.hideTimelineAgyClaudePool && row.isAgyClaudePool {
        // Expand batch hide to individual IDs so unmasking a single pool doesn't show all others.
        var updated = prefs.hiddenTimelineRowIds
        for other in allRows where other.isAgyClaudePool && other.id != row.id {
          updated.insert(other.id)
        }
        updated.remove(row.id)
        prefs.hideTimelineAgyClaudePool = false
        prefs.hiddenTimelineRowIds = updated
      } else {
        prefs.hiddenTimelineRowIds.remove(row.id)
      }
    } else {
      prefs.hiddenTimelineRowIds.insert(row.id)
    }
  }

  func resetTimelineRowFilters() {
    prefs.hideTimelineAgyClaudePool = false
    prefs.hiddenTimelineRowIds.removeAll()
  }

  /// Navigates from a Quota Window Gantt row to the matching filtered Requests view
  /// (or Forecast for web-only providers without local CLI request logs).
  func openTimelineRowTarget(_ row: QuotaWindowRow) {
    switch row.providerKey {
    case "codex":
      provider = "Codex"
      account = ""
      model = ""
      section = .requests
      applyFilters()
    case "claude":
      provider = "Claude Code"
      account = ""
      model = ""
      section = .requests
      applyFilters()
    case "agy":
      provider = "Antigravity"
      let rawLabel: String = {
        if let q = quotas.first(where: { $0.id == row.quotaId }),
          let label = q.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
          !label.isEmpty
        {
          return label
        }
        if row.title.hasPrefix("Antigravity · ") {
          return String(row.title.dropFirst("Antigravity · ".count))
        }
        return ""
      }()
      if !rawLabel.isEmpty && (availableAccounts.isEmpty || availableAccounts.contains(rawLabel)) {
        account = rawLabel
      } else {
        account = ""
      }
      model = ""
      section = .requests
      applyFilters()
    default:
      section = .forecast
    }
  }

  var excludedEventProviders: Set<String> {
    Set(
      Self.allProviderModules.compactMap { mod in
        prefs.hiddenProviders.contains(mod.key) ? mod.eventProvider : nil
      }
    )
  }

  var hiddenProviderLabels: [String] {
    Self.allProviderModules.compactMap { mod in
      prefs.hiddenProviders.contains(mod.key) ? mod.label : nil
    }
  }

  var enabled: [String] {
    ["codex", "claude", "deepseek", "agy"].filter {
      prefs.sources.contains($0) && isProviderVisible($0)
    } + (isProviderVisible("gemini") ? prefs.slots.sorted().map { "web-\($0)" } : [])
  }
  var visible: [Quota] {
    var ids = enabled
    if isProviderVisible("deepseek") && prefs.enableThirdPartyFallback && !ids.contains("deepseek"),
      quotas.contains(where: { $0.id == "deepseek" && $0.sourceTag == OpenCodexFallback.tag })
    {
      ids.append("deepseek")
    }
    let primary = ids.flatMap { id in
      quotas.filter {
        $0.id == id
          || (id == "claude" && Self.isClaude($0))
          || (id == "agy" && ($0.id.hasPrefix("agy-") || $0.id.hasPrefix("manager-")))
      }
    }
    return primary + (isProviderVisible("gemini") ? quotas.filter { $0.id.hasPrefix("cache-") } : [])
  }
  var selected: Bucket? {
    let q = visible.first { $0.id == prefs.selected }
    return q?.buckets.first { $0.name == prefs.window } ?? q?.buckets.first
  }
  var effectivePrices: [Price] {
    let synced = prefs.autoSyncPricingAndFX ? (syncedPricing?.prices ?? []) : []
    return DefaultPrices.effective(custom: prefs.prices, synced: synced)
  }
  var activeUsdToCnyRate: Double {
    if prefs.autoSyncPricingAndFX, let snapshot = syncedPricing, snapshot.rateSource != "手动",
      (1...20).contains(snapshot.usdToCnyRate)
    {
      return snapshot.usdToCnyRate
    }
    return (1...20).contains(prefs.manualUsdToCnyRate) ? prefs.manualUsdToCnyRate : 7.20
  }
  var codexQuota: Quota? {
    visible.first { $0.id == "codex" }
  }
  var claudeAccountQuotas: [Quota] {
    visible.filter { Self.isClaude($0) }
  }
  var deepSeekQuota: Quota? {
    visible.first { $0.id == "deepseek" }
  }
  var agyAccountQuotas: [Quota] {
    visible.filter { $0.id == "agy" || $0.id.hasPrefix("agy-") || $0.id.hasPrefix("manager-") }
  }
  var agyAccountAliases: [String] {
    _ = discoveredConfigPath
    var result: [String] = []
    var seen = Set<String>()
    func appendAlias(_ raw: String?) {
      guard let raw else { return }
      var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if candidate.hasSuffix("（推断）") {
        candidate = String(candidate.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      guard candidate != "未知", candidate != "未归属",
        let safe = LocalConfig.sanitizeAlias(candidate),
        seen.insert(safe).inserted
      else { return }
      result.append(safe)
    }
    if let accounts = config?.accounts {
      for account in accounts {
        appendAlias(account.label)
      }
    }
    for quota in agyAccountQuotas {
      appendAlias(quota.accountLabel)
    }
    for account in availableAccounts {
      appendAlias(account)
    }
    return result.isEmpty ? ["主号", "小号"] : result
  }
  private func orderedAccounts<S: Sequence>(_ raw: S) -> [String] where S.Element == String {
    var order: [String] = []
    var seen = Set<String>()
    func addOrder(_ label: String?) {
      guard let label else { return }
      let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty, seen.insert(trimmed).inserted { order.append(trimmed) }
    }
    for account in config?.accounts ?? [] { addOrder(account.label) }
    for quota in agyAccountQuotas { addOrder(quota.accountLabel) }
    let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
    let unique = Array(Set(raw))
    return unique.sorted { a, b in
      let aUnknown = a == "未知" || a == "未归属"
      let bUnknown = b == "未知" || b == "未归属"
      if aUnknown != bUnknown { return !aUnknown }
      let ra = rank[a] ?? Int.max
      let rb = rank[b] ?? Int.max
      if ra != rb { return ra < rb }
      return a < b
    }
  }
  var geminiWebQuotas: [Quota] {
    visible.filter { $0.id.hasPrefix("web-") || $0.id.hasPrefix("cache-") }
  }
  var dataSourceHealthCount: (healthy: Int, total: Int) {
    let ids = enabled
    let hasLiveAGY = visible.contains {
      Self.isLiveAGY($0)
    }
    let hasClaude = visible.contains {
      Self.isClaude($0)
    }
    let missingEnabled = ids.filter { id in
      if id == "agy" { return !hasLiveAGY }
      if id == "claude" { return !hasClaude }
      return !visible.contains { $0.id == id }
    }.count
    let total = visible.count + missingEnabled
    let healthy = visible.filter { q in
      guard !q.isStale else { return false }
      if errors[q.id] != nil { return false }
      if Self.isClaude(q) && errors["claude"] != nil { return false }
      if Self.isAGY(q) && (q.sourceTag == "实时 CLI" || q.id == "agy") && errors["agy"] != nil {
        return false
      }
      return true
    }.count
    return (healthy, total)
  }
  var filtered: [Event] {
    let excluded = excludedEventProviders
    return events.filter {
      !excluded.contains($0.provider)
        && (provider.isEmpty || provider == $0.provider) && (model.isEmpty || model == $0.model)
        && (account.isEmpty || account == ($0.account ?? "未知"))
        && (hostFilter.isEmpty
          || (hostFilter == Event.localHostFilter ? ($0.host ?? "").isEmpty : $0.host == hostFilter))
    }
  }
  init(isolated: Bool = false, temporary: URL? = nil) {
    let defaultDir = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("AIUsage")
    if let temporary {
      persistsPreferences = false
      dataDirectory = temporary
      prefs = Preferences()
      store = try? Store(directory: temporary)
      return
    }
    if isolated {
      persistsPreferences = false
      dataDirectory = defaultDir
      prefs = Preferences()
      store = nil
      return
    }
    persistsPreferences = true
    dataDirectory = defaultDir
    prefs =
      (UserDefaults.standard.data(forKey: "settings").flatMap {
        try? JSONDecoder().decode(Preferences.self, from: $0)
      }) ?? Preferences()
    store = try? Store(directory: defaultDir)
    if store == nil { scanError = "无法打开本地统计库" }
  }
  func boot() {
    guard !started else { return }
    started = true
    openCodexStatusText = prefs.enableThirdPartyFallback ? "待检测" : "已关闭"
    ccSwitchFallbackStatusText = openCodexStatusText
    discover()
    WebLogin.shared.configure(mode: prefs.geminiMode, slots: prefs.slots)
    hasManualGeminiCookie = Vault.hasManualCookie()
    Task {
      let gen = cacheGeneration
      if let models = try? await store?.usedModels(), gen == cacheGeneration {
        usedModelNames = Set(models).union(events.map(\.model))
      }
      syncedPricing = try? await store?.remotePricing()
      if prefs.autoSyncPricingAndFX,
        Date().timeIntervalSince(syncedPricing?.updatedAt ?? .distantPast) > 7 * 86400
      {
        lastAutoPricingAttempt = Date()
        Task { await syncRemotePricingAndRate(manual: false) }
      }
      let loaded = (try? await store?.quotas()) ?? []
      if cacheGeneration == gen {
        let liveScope = geminiScopePrefix
        quotas = loaded.filter { q in
          if Self.isFallback(q) || q.sourceTag == T3AgyQuota.tag { return false }
          if q.id.hasPrefix("manager-") || q.id.hasPrefix("cache-") { return false }
          if q.id.hasPrefix("web-") {
            return q.accountId?.hasPrefix(liveScope) == true
          }
          return true
        }
      }
      await scan()
      await pruneExpiredHistory(manual: false)
      syncAllRemotes(manual: false)
      tick()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(isPopoverOpen || isMainWindowOpen ? 30 : 60))
        tick()
      }
    }
  }
  func tick() {
    let clock = Date()
    if prefs.retentionDays > 0, clock.timeIntervalSince(lastPruneDate) > 86400 {
      Task { await pruneExpiredHistory(manual: false) }
    }
    if prefs.autoSyncPricingAndFX, !syncingPricing,
      clock.timeIntervalSince(syncedPricing?.updatedAt ?? .distantPast) > 7 * 86400,
      clock.timeIntervalSince(lastAutoPricingAttempt) > 6 * 3600
    {
      lastAutoPricingAttempt = clock
      Task { await syncRemotePricingAndRate(manual: false) }
    }
    if isPopoverOpen || isMainWindowOpen { now = clock }
    if isMainWindowOpen && (timeRange == .hour1 || timeRange == .hour5)
      && clock.timeIntervalSince(lastRollingReload) >= 60
    {
      lastRollingReload = clock
      Task { await reload() }
    }
    if clock.timeIntervalSince(lastScan ?? .distantPast) >= 180 { Task { await scan() } }
    syncAllRemotes(manual: false)
    refresh(manual: false)
  }

  private func remoteScanSources() -> [RemoteScanSource] {
    prefs.remoteHosts.filter(\.enabled).map { host in
      RemoteScanSource(
        host: host.name,
        home: RemoteSync.mirrorHome(baseDirectory: dataDirectory, hostId: host.id),
        defaultAgyAccount: host.defaultAgyAccount)
    }
  }

  private func remoteMirrorHomes() -> [URL] {
    prefs.remoteHosts.filter(\.enabled).map {
      RemoteSync.mirrorHome(baseDirectory: dataDirectory, hostId: $0.id)
    }
  }

  func syncRemoteHost(_ host: RemoteHostConfig, manual: Bool = false) async {
    guard !remoteSyncing.contains(host.id) else { return }
    remoteSyncing.insert(host.id)
    remoteAttempts[host.id] = Date()
    let baseDir = dataDirectory
    let password = host.authMode == .password ? Vault.readRemotePassword(hostId: host.id) : nil
    let status = await RemoteSync.sync(host: host, baseDirectory: baseDir, password: password)
    remoteSyncing.remove(host.id)
    remoteStatuses[host.id] = status
    if status.ok && (status.fileCount > 0 || manual) {
      await scan()
    }
  }

  func testRemoteHost(_ host: RemoteHostConfig, passwordOverride: String?) async -> RemoteSyncStatus {
    let pw: String?
    if host.authMode == .password {
      if let passwordOverride, !passwordOverride.isEmpty {
        pw = passwordOverride
      } else {
        pw = Vault.readRemotePassword(hostId: host.id)
      }
    } else {
      pw = nil
    }
    return await RemoteSync.testConnection(host: host, password: pw)
  }

  func syncAllRemotes(manual: Bool = false) {
    let clock = Date()
    for host in prefs.remoteHosts where host.enabled {
      guard !remoteSyncing.contains(host.id) else { continue }
      if !manual {
        let interval = Double(min(60, max(2, host.intervalMinutes))) * 60.0
        if clock.timeIntervalSince(remoteAttempts[host.id] ?? .distantPast) < interval {
          continue
        }
      }
      Task { await syncRemoteHost(host, manual: manual) }
    }
  }

  func addOrUpdateRemoteHost(_ host: RemoteHostConfig) {
    if let idx = prefs.remoteHosts.firstIndex(where: { $0.id == host.id }) {
      prefs.remoteHosts[idx] = host
    } else {
      prefs.remoteHosts.append(host)
    }
    if host.enabled && started {
      Task { await syncRemoteHost(host, manual: true) }
    } else {
      Task { await scan() }
    }
  }

  func removeRemoteHost(id: String) {
    prefs.remoteHosts.removeAll { $0.id == id }
    remoteStatuses.removeValue(forKey: id)
    remoteAttempts.removeValue(forKey: id)
    remoteSyncing.remove(id)
    Vault.deleteRemotePassword(hostId: id)
    RemoteSync.removeMirror(baseDirectory: dataDirectory, hostId: id)
    Task { await scan() }
  }

  func setHostFilter(_ value: String) {
    guard hostFilter != value else { return }
    hostFilter = value
    page = 0
    applyFilters()
  }
  func interval(_ id: String) -> Double {
    switch id {
    case "codex": Double(max(2, prefs.codexIntervalMinutes)) * 60.0
    case let s where s == "claude" || s.hasPrefix("claude-"):
      Double(max(2, prefs.claudeIntervalMinutes)) * 60.0
    case let s where s == "agy" || s.hasPrefix("agy-") || s.hasPrefix("manager-"):
      Double(max(5, prefs.agyIntervalMinutes)) * 60.0
    case "deepseek": Double(max(5, prefs.deepseekIntervalMinutes)) * 60.0
    default: Double(max(10, prefs.geminiWebIntervalMinutes)) * 60.0
    }
  }
  func refresh(manual: Bool = true) {
    if manual { Task { await scan() } }
    var ids = enabled
    let fallback = prefs.enableThirdPartyFallback
    if fallback && isProviderVisible("deepseek") && !ids.contains("deepseek") {
      ids.append("deepseek")
    }
    var shared: Task<OpenCodexFallback?, Never>?
    func pool() async -> OpenCodexFallback? {
      guard fallback, prefs.enableThirdPartyFallback else { return nil }
      if let shared { return await shared.value }
      let base = home
      let task =
        poolTask
        ?? Task {
          // Strictly passive read of existing local quota-pool snapshot (no unsolicited active probes).
          await OpenCodexFallback.fetch(home: base, enabled: fallback, manual: false)
        }
      shared = task
      poolTask = task
      let result = await task.value
      guard !task.isCancelled, prefs.enableThirdPartyFallback else { return nil }
      if poolTask == task { poolTask = nil }
      openCodexFallbackActive = result != nil
      openCodexStatusText = result.map { "已连接 · 127.0.0.1:\($0.port)" } ?? "本机未运行 OpenCodex"
      return result
    }
    for id in ids where !active.contains(id) {
      let probe = fallback && id == "deepseek"
      let last =
        attempts[id]
        ?? (probe
          ? nil
          : (id == "claude"
            ? quotas.filter { Self.isClaude($0) }.map(\.time).max()
            : quotas.first { $0.id == id }?.time))
        ?? .distantPast
      let wait = interval(id) * pow(2.0, Double(min(3, failures[id] ?? 0)))
      guard manual || (!blocked.contains(id) && Date().timeIntervalSince(last) >= wait) else {
        continue
      }
      active.insert(id)
      let attempt = Date()
      let gen = cacheGeneration
      let expectedScope = geminiScopePrefix
      attempts[id] = attempt
      let task = Task {
        defer { if attempts[id] == attempt { active.remove(id) } }
        guard attempts[id] == attempt, cacheGeneration == gen else { return }
        do {
          var q: Quota
          switch id {
          case "codex":
            do { q = try await LiveQuota.codex() } catch {
              guard attempts[id] == attempt, let cached = await pool()?.codex else { throw error }
              q = cached
            }
          case "claude":
            let base = home
            let detected = config
            claudeGeneration &+= 1
            let claudeGen = claudeGeneration
            var values = await Task.detached {
              ClaudeQuota.read(home: base, config: detected)
            }.value
            guard attempts[id] == attempt, cacheGeneration == gen,
              claudeGeneration == claudeGen, prefs.sources.contains("claude")
            else { return }
            if !values.isEmpty {
              let raw = values
              if let store { values = try await store.observeBatch(values) }
              guard attempts[id] == attempt, cacheGeneration == gen,
                claudeGeneration == claudeGen, prefs.sources.contains("claude")
              else { return }
              rawClaudeSnapshots = raw
              let previous = quotas
              let updated = quotas.filter { !Self.isClaude($0) } + values
              let changed = updated != quotas
              if changed { quotas = updated }
              ensureSelection()
              errors[id] = nil
              failures[id] = 0
              blocked.remove(id)
              if changed { await save() }
              if prefs.alerts {
                for value in values where attempts[id] == attempt {
                  await Alerts.send(
                    value, previous: previous.first { $0.id == value.id },
                    threshold: prefs.threshold)
                }
              }
            } else {
              rawClaudeSnapshots = nil
              let updated = quotas.filter { !Self.isClaude($0) }
              let changed = updated != quotas
              if changed { quotas = updated }
              ensureSelection()
              errors[id] = nil
              failures[id] = 0
              blocked.remove(id)
              if changed { await save() }
            }
            return
          case "agy":
            if prefs.t3AgyLive, try await refreshT3(attempt: attempt, generation: gen) { return }
            q = try await LiveQuota.agy()
            q.sourceTag = "实时 CLI"
            if let config { q = config.identify(q, snapshots: snapshots, home: home) }
          case "deepseek":
            if prefs.sources.contains(id) {
              do {
                let key = try await Task.detached { try Vault.read() }.value
                q = try await LiveQuota.deepSeek(key: key)
                // Probe connection status independently without delaying the official result.
                if fallback && attempts[id] == attempt {
                  Task { if attempts[id] == attempt { _ = await pool() } }
                }
              } catch {
                guard attempts[id] == attempt, let cached = await pool()?.deepSeek else {
                  throw error
                }
                q = cached
              }
            } else {
              guard let cached = await pool()?.deepSeek else {
                if attempts[id] == attempt, deepSeekQuota != nil {
                  errors[id] = "OpenCodex 暂无可用余额"
                }
                return
              }
              q = cached
            }
          default:
            let slot = Int(id.dropFirst(4)) ?? 0
            switch prefs.geminiMode {
            case .chromeAuto:
              let profile = prefs.geminiChromeProfile
              let userHome = home
              q = try await ChromeCookies.fetchGeminiQuota(
                slot: slot, profile: profile, home: userHome)
              q.sourceTag = "Chrome Cookie"
            case .manualCookie:
              let header = try await Task.detached { try Vault.read(web: true) }.value
              q = try await AdditionalQuota.manualGemini(slot: slot, header: header)
              q.sourceTag = "手动 Cookie"
            case .webKitFallback:
              q = try await WebLogin.shared.fetch(slot: slot)
              q.sourceTag = "WebKit"
            }
            q.accountId = expectedScope + (config?.slots[slot]?.id ?? id)
            q.accountLabel = config?.slots[slot]?.label ?? "账号 \(slot)"
          }
          guard attempts[id] == attempt, cacheGeneration == gen else { return }
          if id.hasPrefix("web-"), geminiScopePrefix != expectedScope { return }
          if let store { q = try await store.observe(q) }
          guard attempts[id] == attempt, cacheGeneration == gen else { return }
          let previous = quotas.first { $0.id == q.id }
          var updated = quotas.filter { $0.id != q.id && $0.id != id }
          if id == "agy" {
            updated.removeAll(where: Self.isAGY)
            updated += mergedAGY([q])
          } else {
            updated.append(q)
          }
          let changed = updated != quotas
          if changed { quotas = updated }
          ensureSelection()
          errors[id] = nil
          failures[id] = 0
          blocked.remove(id)
          if changed { await save() }
          if prefs.alerts { await Alerts.send(q, previous: previous, threshold: prefs.threshold) }
        } catch {
          guard attempts[id] == attempt else { return }
          failures[id, default: 0] += 1

          if let failure = error as? LiveQuotaError {
            switch failure {
            case .unauthorized, .notLoggedIn, .validationRequired, .missingCredential:
              blocked.insert(id)
            default: break
            }
          }
          if let issue = error as? DataIssue, issue == .login || issue == .denied {
            blocked.insert(id)
          }
          if let cookieErr = error as? ChromeCookieError {
            switch cookieErr {
            case .keychainDenied, .keychainNotFound, .keychainTimeout, .invalidProfile,
              .databaseNotFound, .noMatchingCookies:
              blocked.insert(id)
            case .databaseReadFailed:
              break
            }
          }
          if fallback && (id == "codex" || id == "deepseek") {
            // Keep retrying the local pool even when native credentials are missing.
            blocked.remove(id)
          }
          errors[id] =
            error is URLError
            ? "网络请求失败，请检查连接" : (error as? LocalizedError)?.errorDescription ?? "查询失败，请检查登录状态和网络"
        }
      }
      if id == "agy" { agyTask = task }
    }
  }
  // Return false only when no configured T3 identity is available for this refresh.
  private func refreshT3(attempt: Date, generation: UInt64) async throws -> Bool {
    let id = "agy"
    var batch = T3AgyQuota.Result()
    if let config { batch = try await T3AgyQuota.query(home: home, config: config) }
    guard attempts[id] == attempt, cacheGeneration == generation else { return true }
    if batch.quotas.isEmpty && batch.failed.isEmpty {
      t3Status = .unmatched
      if quotas.contains(where: { $0.sourceTag == T3AgyQuota.tag }) {
        quotas = quotas.filter { !Self.isAGY($0) } + mergedAGY([])
        await save()
      }
      return attempts[id] != attempt || cacheGeneration != generation
    }
    var values = batch.quotas
    if let store { values = try await store.observeBatch(values) }
    guard attempts[id] == attempt, cacheGeneration == generation else { return true }
    let previous = quotas
    quotas = quotas.filter { !Self.isAGY($0) } + mergedAGY(values)
    if batch.failed.isEmpty {
      t3Status = .ready
    } else {
      t3Status = values.isEmpty ? .failed(batch.failed) : .partial(batch.failed)
    }
    errors[id] = values.isEmpty ? "T3 实时查询失败，请检查 T3 登录状态和账号身份配置" : nil
    failures[id] = values.isEmpty ? (failures[id] ?? 0) + 1 : 0
    blocked.remove(id)
    ensureSelection()
    await save()
    if prefs.alerts {
      for value in values where attempts[id] == attempt {
        await Alerts.send(value, previous: previous.first { $0.id == value.id }, threshold: prefs.threshold)
      }
    }
    return true
  }

  private func mergedAGY(_ live: [Quota]) -> [Quota] {
    let verified = Set(live.filter { $0.sourceTag == T3AgyQuota.tag }.map(\.id))
    let all = live + snapshots.filter { !verified.contains($0.id) }
    return config?.merged(all) ?? all
  }
  func save() async {
    do { try await store?.persist(visible) } catch { scanError = "额度快照保存失败" }
    if isMainWindowOpen { await refreshForecasts() }
    publish()
  }

  func refreshForecasts() async {
    guard isMainWindowOpen else { return }
    let gen = cacheGeneration
    forecastRevision &+= 1
    let rev = forecastRevision
    guard let store else {
      recomputeForecastsFromCache()
      return
    }
    let clock = Date()
    let history = (try? await store.forecastHistory()) ?? [:]
    let profiles = (try? await store.usageActivityProfiles(days: 30, now: clock)) ?? [:]
    guard isMainWindowOpen, gen == cacheGeneration, rev == forecastRevision else { return }
    forecastHistoryCache = history
    activityProfiles = profiles
    var next = buildForecastsFromCache(now: clock)

    // Exact single-pool Codex token-per-percent calibration (never mixes multi-pool or multi-account providers).
    if let codexQ = visible.first(where: { $0.id == "codex" }),
      let list = next["codex"],
      !codexQ.buckets.contains(where: { $0.name.contains(" · ") })
    {
      var updated = list
      for i in updated.indices where updated[i].segmentDrop >= 3.0 {
        guard let segStart = updated[i].segmentStart, codexQ.time > segStart else { continue }
        if let tokens = try? await store.weightedTokens(
          provider: "Codex", from: segStart, to: codexQ.time),
          tokens > 0
        {
          updated[i].weightedTokensPerPercent = tokens / updated[i].segmentDrop
        }
      }
      guard isMainWindowOpen, gen == cacheGeneration, rev == forecastRevision else { return }
      next["codex"] = updated
    }

    // Exact single-pool Claude Code token-per-percent calibration.
    if claudeAccountQuotas.count == 1,
      let claudeQ = claudeAccountQuotas.first,
      let list = next[claudeQ.id]
    {
      var updated = list
      for i in updated.indices where updated[i].segmentDrop >= 3.0 {
        guard let segStart = updated[i].segmentStart, claudeQ.time > segStart else { continue }
        if let tokens = try? await store.weightedTokens(
          provider: "Claude Code", from: segStart, to: claudeQ.time),
          tokens > 0
        {
          updated[i].weightedTokensPerPercent = tokens / updated[i].segmentDrop
        }
      }
      guard isMainWindowOpen, gen == cacheGeneration, rev == forecastRevision else { return }
      next[claudeQ.id] = updated
    }
    quotaForecasts = next
  }

  private func buildForecastsFromCache(now clock: Date = Date()) -> [String: [QuotaBucketForecast]] {
    var next = [String: [QuotaBucketForecast]]()
    for q in visible where !q.buckets.isEmpty && q.id != "deepseek" {
      let prov = QuotaForecastEngine.canonicalProvider(for: q)
      let ownProfile = activityProfiles[prov]
      let profile = (ownProfile?.activeDays ?? 0) >= 3 ? ownProfile : activityProfiles["_all"]
      let sourceLabel = (ownProfile?.activeDays ?? 0) >= 3 ? prov : "全局"
      next[q.id] = q.buckets.map { b in
        let key = QuotaForecastEngine.seriesKey(quota: q, bucketName: b.name)
        let samples = forecastHistoryCache[key] ?? []
        return QuotaForecastEngine.analyze(
          quota: q, bucket: b, history: samples, profile: profile,
          profileSourceLabel: sourceLabel, now: clock)
      }
    }
    return next
  }

  func recomputeForecastsFromCache(now clock: Date = Date()) {
    quotaForecasts = buildForecastsFromCache(now: clock)
  }
  func publish() {
    guard persistsPreferences else { return }
    guard let file = WidgetSnapshotFile.url() else {
      note = "无法定位小组件快照"
      return
    }
    let sum = todaySummary
    let list = visible.sorted { a, b in a.id == prefs.selected && b.id != prefs.selected }.map {
      q in
      var safe = q
      safe.accountId = nil
      safe.sourceTag = nil
      if safe.id != "deepseek" { safe.detail = "" }
      return safe
    }
    let data = Snapshot(
      quotas: list, count: sum.count, input: sum.input, date: Date(), threshold: prefs.threshold)
    do {
      try WidgetSnapshotFile.write(JSONEncoder().encode(data), to: file)
      // Avoid waking UsageWidget.appex (~30 MB) when no desktop/Notification Center widget is configured.
      WidgetCenter.shared.getCurrentConfigurations { result in
        if case .success(let configs) = result, !configs.isEmpty {
          WidgetCenter.shared.reloadAllTimelines()
        }
      }
    } catch { note = "小组件快照写入失败" }
  }
  nonisolated private static func isAGY(_ q: Quota) -> Bool {
    q.id == "agy" || q.id.hasPrefix("agy-") || q.id.hasPrefix("manager-")
  }
  func scan(force: Bool = false) async {
    guard let store, !scanning else { return }
    scanning = true
    let gen = cacheGeneration
    defer {
      scanning = false
      _ = malloc_zone_pressure_relief(nil, 0)
    }
    if started && config == nil && prefs.autoDiscoverConfig { discover() }
    do {
      let remotes = remoteScanSources()
      let remoteHomes = remoteMirrorHomes()
      let result = try await store.scan(
        home: home, extra: prefs.folders, remotes: remotes, force: force)

      guard cacheGeneration == gen else { return }
      let previous = lastScan
      report = result
      lastScan = Date()
      scanError = ""
      let mapping = prefs.mapping ?? config?.url
      if let config = mapping, force || previous == nil || result.changes > 0 {
        let base = home
        do {
          hints = try await attribution.hints(
            home: base, config: config, extraHomes: remoteHomes, force: force)
        } catch {
          scanError = "归属映射不可用"
          hints = [:]
        }
      } else if mapping == nil && !hints.isEmpty {
        hints = [:]
      }
      let supplemented = await supplementHistory(store: store, generation: gen)
      guard cacheGeneration == gen else { return }
      if supplemented || result.changes > 0 || previous == nil
        || !Calendar.current.isDateInToday(previous!)
        || force
      {
        await reload()
      }
      var cached = [Quota]()
      if let url = prefs.cachedWeb {
        do { cached = try AdditionalQuota.webCache(url) } catch {
          scanError = "Gemini Web 快照不可用"
          cached = quotas.filter { $0.id.hasPrefix("cache-") }
        }
      }
      let base = home
      let fallback = prefs.enableThirdPartyFallback
      let manual = prefs.managers
      let detected = config
      var scanned: [Quota] = await Task.detached {
        guard fallback else { return [] }
        if let detected { return detected.snapshots(home: base, managers: manual) }
        return manual.compactMap { try? AdditionalQuota.manager($0.key, alias: $0.value) }
      }.value
      guard cacheGeneration == gen else { return }
      guard fallback == prefs.enableThirdPartyFallback else { return }
      if !fallback {
        ccSwitchFallbackStatusText = "已关闭"
      } else if prefs.autoSupplementHistory
        && historyStamps[base.appendingPathComponent(".cc-switch/cc-switch.db")] != nil
      {
        ccSwitchFallbackStatusText = "已开启自动增量补充"
      } else if scanned.contains(where: { $0.sourceTag == "CC 缓存" }) {
        ccSwitchFallbackStatusText = "已接入 AGY 缓存"
      } else {
        ccSwitchFallbackStatusText =
          FileManager.default.fileExists(
            atPath: base.appendingPathComponent(".cc-switch/cc-switch.db").path)
          ? "已检测到 CC Switch" : "未检测到 CC Switch"
      }
      if fallback && scanned.count < manual.count { scanError = "部分 Manager 快照不可用" }
      let cacheIDs = Set(cached.map(\.id))
      scanned += cached
      if rawSnapshots != scanned {
        let raw = scanned
        let observed = try? await store.observeBatch(raw)
        guard cacheGeneration == gen, fallback == prefs.enableThirdPartyFallback else { return }
        if let observed {
          rawSnapshots = raw
          scanned = observed
        } else {
          rawSnapshots = nil
          scanError = "额度历史保存失败"
        }
        snapshots = scanned.filter { !cacheIDs.contains($0.id) }
        webSnapshots = scanned.filter { cacheIDs.contains($0.id) }
      }
      guard cacheGeneration == gen else { return }
      var claudeValues: [Quota] = []
      var replaceClaudeQuotas = false
      if prefs.sources.contains("claude") && isProviderVisible("claude") {
        claudeGeneration &+= 1
        let claudeGen = claudeGeneration
        let rawClaude = await Task.detached {
          ClaudeQuota.read(home: base, config: detected)
        }.value
        guard cacheGeneration == gen else { return }
        if claudeGeneration == claudeGen, prefs.sources.contains("claude") {
          replaceClaudeQuotas = true
          if !rawClaude.isEmpty {
            if rawClaudeSnapshots != rawClaude {
              if let observed = try? await store.observeBatch(rawClaude) {
                guard cacheGeneration == gen else { return }
                if claudeGeneration == claudeGen, prefs.sources.contains("claude") {
                  rawClaudeSnapshots = rawClaude
                  claudeValues = observed
                } else {
                  replaceClaudeQuotas = false
                }
              } else {
                rawClaudeSnapshots = nil
                claudeValues = rawClaude
              }
            } else {
              let existing = quotas.filter { Self.isClaude($0) }
              claudeValues = existing.isEmpty ? rawClaude : existing
            }
          } else {
            rawClaudeSnapshots = nil
          }
          if replaceClaudeQuotas { errors["claude"] = nil }
        }
      }
      guard cacheGeneration == gen else { return }
      let live = quotas.filter { Self.isLiveAGY($0) }
      let group = mergedAGY(live)
      let baseQuotas = quotas.filter {
        !Self.isAGY($0) && !$0.id.hasPrefix("cache-")
          && (!replaceClaudeQuotas || !Self.isClaude($0))
      }
      let next = baseQuotas + claudeValues + group + webSnapshots
      let changed = next != quotas
      if changed { quotas = next }
      ensureSelection()
      if changed && replaceClaudeQuotas && claudeValues.isEmpty {
        try? await store.persist(visible)
      }
      if changed && isMainWindowOpen {
        await refreshForecasts()
      }
      if changed || supplemented || result.changes > 0 || previous == nil
        || !Calendar.current.isDateInToday(previous!)
      {
        publish()
      }
      let roots = [
        ".codex/sessions", ".claude/projects", ".claude.json", ".cc-switch/claude-accounts",
        ".gemini/antigravity/conversations",
        ".gemini/antigravity-cli/conversations",
      ].map { home.appendingPathComponent($0) }
      let files = await store.recent
      let existingPaths = Set(
        (roots + files + prefs.folders).map { $0.standardizedFileURL.path }.filter {
          FileManager.default.fileExists(atPath: $0)
        })
      let claudeJsonPath = home.appendingPathComponent(".claude.json").standardizedFileURL.path
      let watchKeys = Set(existingPaths.map { path in
        if path == claudeJsonPath,
          let inode = (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber]) as? UInt64
        {
          return "\(path)#\(inode)"
        }
        return path
      })
      if watchKeys != watched {
        watched = watchKeys
        watching.refresh(existingPaths.map { URL(fileURLWithPath: $0) }) { [weak self] in
          Task { @MainActor in self?.scheduleScan() }
        }
      }
      if result.changes > 0 || supplemented { try? await store.checkpointAndShrink() }
    } catch { scanError = "本地采集失败，请检查路径与权限" }
  }
  private struct FileStamp: Equatable, Sendable {
    let size, inode: UInt64
    let modified: Date

    init?(_ path: String) {
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        attrs[.type] as? FileAttributeType == .typeRegular,
        let size = attrs[.size] as? UInt64, let inode = attrs[.systemFileNumber] as? UInt64,
        let modified = attrs[.modificationDate] as? Date
      else { return nil }
      self.size = size
      self.inode = inode
      self.modified = modified
    }
  }

  private func supplementHistory(store: Store, generation: UInt64) async -> Bool {
    var changed = false
    for path in [".opencodex/usage.jsonl", ".cc-switch/cc-switch.db"] {
      guard prefs.enableThirdPartyFallback, prefs.autoSupplementHistory,
        generation == cacheGeneration
      else { break }
      let file = home.appendingPathComponent(path)
      let cc = file.pathExtension == "db"
      let previous = historyStamps[file]
      do {
        guard let main = FileStamp(file.path) else { continue }
        var stamps = [main]
        if cc, let wal = FileStamp(file.path + "-wal") { stamps.append(wal) }
        guard stamps != previous else { continue }

        // Bound both cold-start memory and transaction size. Persist each page
        // before reading the next one, and mark the file done only at EOF.
        while true {
          let (rows, cursor, more) = try await Task.detached(priority: .utility) {
            () -> ([Event], SupplementCursor, Bool) in
            if cc {
              let batch = try await History.readCCSwitchPage(
                url: file, cursor: store.ccSwitchCursor(), limit: 2048)
              return (batch.events, .ccSwitch(batch.cursor), batch.hasMore)
            }
            let batch = try await History.readOpenCodexPage(
              url: file, cursor: store.openCodexCursor(), limit: 2048)
            return (batch.events, .openCodex(batch.cursor), batch.hasMore)
          }.value
          guard generation == cacheGeneration, prefs.enableThirdPartyFallback,
            prefs.autoSupplementHistory, !Task.isCancelled
          else { return changed }
          let result = try await store.history(rows, commit: true, cursor: cursor)
          changed = changed || result.inserted > 0 || result.linked > 0
          guard generation == cacheGeneration else { return changed }
          if !more { break }
        }
        historyStamps[file] = stamps
      } catch { scanError = cc ? "CC Switch 历史补充失败" : "OpenCodex 历史补充失败" }
    }
    return changed
  }

  private func scheduleScan() {
    debounce?.cancel()
    debounce = Task {
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { await scan() }
    }
  }
  func reload() async {
    guard let store else { return }
    revision += 1
    let stamp = revision
    filterTask?.cancel()
    pageTask?.cancel()
    filterRevision &+= 1
    pageRevision &+= 1
    let filterStamp = filterRevision
    let pageStamp = pageRevision
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date())
    let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
    let (from, to) = timeRange.bounds(now: Date(), customStart: start, customEnd: end)
    let bindings = prefs.bindings
    let currentHints = hints
    let prices = effectivePrices
    let curRange = timeRange
    let curProvider = provider
    let curModel = model
    let curAccount = account
    let curHost = hostFilter
    let curSortKey = sortKey
    let curSortAsc = sortAscending
    let curPage = page
    let curPageSize = prefs.pageSize
    let excluded = excludedEventProviders

    if let models = try? await store.usedModels(), revision == stamp {
      usedModelNames = Set(models)
    }
    guard revision == stamp else { return }
    do {
      let todaySnap = try await store.todayAnalytics(
        from: day, to: tomorrow, prices: prices, excludedProviders: excluded,
        bindings: bindings, hints: currentHints)
      guard revision == stamp else { return }
      todaySummary = todaySnap.summary
      todayProviders = todaySnap.providers
      todayPerf = todaySnap.perf
      guard isMainWindowOpen else { return }

      // Zero-allocation SQLite streaming: never materialize 65k Event structs in Dashboard RAM.
      let opts = try await store.filterOptions(
        from: from, to: to, excludedProviders: excluded, bindings: bindings, hints: currentHints)
      let hostList = try await store.hosts(from: from, to: to, excludedProviders: excluded)
      let rangeSnap = try await store.analytics(
        from: from, to: to, range: curRange,
        provider: curProvider, model: curModel, account: curAccount, host: curHost,
        excludedProviders: excluded,
        bindings: bindings, hints: currentHints, prices: prices)
      let reqPage = try await store.requestsPage(
        from: from, to: to,
        provider: curProvider, model: curModel, account: curAccount, host: curHost,
        excludedProviders: excluded,
        sortKey: curSortKey, ascending: curSortAsc, page: curPage, pageSize: curPageSize,
        bindings: bindings, hints: currentHints)
      guard revision == stamp, isMainWindowOpen else { return }

      availableAccounts = orderedAccounts(opts.accounts)
      availableModels = opts.models
      availableHosts = hostList
      usedModelNames.formUnion(opts.models)
      if filterRevision == filterStamp {
        rangeSummary = rangeSnap.summary
        modelBreakdowns = rangeSnap.models
        trendPoints = rangeSnap.trend
        performanceRows = rangeSnap.perf
      }
      if pageRevision == pageStamp {
        requestsPage = reqPage
        if page != reqPage.page { page = reqPage.page }
      }
      await refreshForecasts()
      _ = malloc_zone_pressure_relief(nil, 0)
    } catch { scanError = "查询失败，保留上次数据" }
  }
  func loadHistory(oc: URL?, cc: URL?) async {
    guard let store else { return }
    importing = true
    defer { importing = false }
    do {
      let rows = try await Task.detached { try History.read(oc: oc, cc: cc) }.value
      let report = try await store.history(rows, commit: false)
      guard isMainWindowOpen else { return }
      history = rows
      preview = report
    } catch { note = "历史读取失败，请确认文件类型和权限" }
  }
  func commit() async {
    guard let store, let preview else { return }
    importing = true
    defer {
      importing = false
      history = []
      self.preview = nil
    }
    do {
      let history = self.history
      let check = try await store.history(history, commit: false)
      guard check.summary == preview.summary else {
        note = "本地记录有变化，请重新预览"
        return
      }
      note = try await store.history(history, commit: true, expected: preview).summary
      await reload()
    } catch { note = "导入失败，已回滚" }
  }

  // MARK: - V0.4 / V0.5 Shared UI-Backend Contract Helpers

  func setMainWindowOpen(_ open: Bool) {
    guard open != isMainWindowOpen else { return }
    isMainWindowOpen = open
    if open {
      now = Date()
      Task { await reload() }
    } else {
      revision += 1
      filterRevision &+= 1
      pageRevision &+= 1
      forecastRevision &+= 1
      filterTask?.cancel()
      filterTask = nil
      pageTask?.cancel()
      pageTask = nil
      events = []
      today = []
      history = []
      cachedSortedEvents = []
      preview = nil
      rangeSummary = Summary([])
      modelBreakdowns = []
      trendPoints = []
      performanceRows = []
      availableAccounts = []
      availableModels = []
      quotaForecasts = [:]
      activityProfiles = [:]
      forecastHistoryCache = [:]
      requestsPage = RequestsPage(pageSize: prefs.pageSize)
      if let store { Task { await store.releaseMemory() } }
    }
    scheduleMemoryTrim()
  }

  func setPopoverOpen(_ open: Bool) {
    isPopoverOpen = open
    if open { now = Date() }
    scheduleMemoryTrim()
  }

  private func scheduleMemoryTrim() {
    trimTask?.cancel()
    guard !isMainWindowOpen, !isPopoverOpen else { return }
    // Allow the window close animation and SwiftUI teardown to finish first.
    trimTask = Task {
      try? await Task.sleep(for: .milliseconds(600))
      guard !Task.isCancelled else { return }
      _ = malloc_zone_pressure_relief(nil, 0)
    }
  }

  func setTimeRange(_ newRange: TimeRange) {
    timeRange = newRange
    switch newRange {
    case .day1: range = 1
    case .day7: range = 7
    case .day30: range = 30
    case .custom: range = 0
    default: range = 7
    }
    page = 0
    Task { await reload() }
  }

  func setSort(_ key: RequestSortKey) {
    if sortKey == key {
      sortAscending.toggle()
    } else {
      sortKey = key
      sortAscending = false
    }
    page = 0
    refreshRequestsPageOnly()
  }

  func setSort(_ key: RequestSortKey, ascending: Bool) {
    guard sortKey != key || sortAscending != ascending else { return }
    sortKey = key
    sortAscending = ascending
    page = 0
    refreshRequestsPageOnly()
  }

  func setPage(_ newPage: Int) {
    page = max(0, min(newPage, max(0, requestsPage.totalPages - 1)))
    refreshRequestsPageOnly()
  }

  func setPageSize(_ size: Int) {
    prefs.pageSize = size
    page = 0
    refreshRequestsPageOnly()
  }

  func resetFilters() {
    provider = ""
    account = ""
    model = ""
    hostFilter = ""
    page = 0
    applyFilters()
  }

  func applyFilters() {
    page = 0
    guard let store else {
      recomputeRangeFromMemory()
      return
    }
    guard isMainWindowOpen else { return }
    filterTask?.cancel()
    pageTask?.cancel()
    filterRevision &+= 1
    pageRevision &+= 1
    let rev = filterRevision
    let pageRev = pageRevision
    let (from, to) = timeRange.bounds(now: Date(), customStart: start, customEnd: end)
    let curRange = timeRange
    let curProvider = provider
    let curModel = model
    let curAccount = account
    let curHost = hostFilter
    let curSortKey = sortKey
    let curSortAsc = sortAscending
    let curPageSize = prefs.pageSize
    let bindings = prefs.bindings
    let currentHints = hints
    let prices = effectivePrices
    let excluded = excludedEventProviders
    filterTask = Task {
      do {
        let rangeSnap = try await store.analytics(
          from: from, to: to, range: curRange,
          provider: curProvider, model: curModel, account: curAccount, host: curHost,
          excludedProviders: excluded,
          bindings: bindings, hints: currentHints, prices: prices)
        guard !Task.isCancelled, rev == filterRevision else { return }
        let reqPage = try await store.requestsPage(
          from: from, to: to,
          provider: curProvider, model: curModel, account: curAccount, host: curHost,
          excludedProviders: excluded,
          sortKey: curSortKey, ascending: curSortAsc, page: 0, pageSize: curPageSize,
          bindings: bindings, hints: currentHints)
        guard !Task.isCancelled, isMainWindowOpen, rev == filterRevision else { return }
        rangeSummary = rangeSnap.summary
        modelBreakdowns = rangeSnap.models
        trendPoints = rangeSnap.trend
        performanceRows = rangeSnap.perf
        if pageRev == pageRevision {
          requestsPage = reqPage
          if page != reqPage.page { page = reqPage.page }
        }
      } catch {
        if !Task.isCancelled, rev == filterRevision {
          scanError = "筛选查询失败，保留上次数据"
        }
      }
    }
  }

  private func refreshRequestsPageOnly() {
    guard let store else {
      sortFilteredEvents()
      sliceCurrentPage()
      return
    }
    guard isMainWindowOpen else { return }
    pageTask?.cancel()
    pageRevision &+= 1
    let rev = pageRevision
    let (from, to) = timeRange.bounds(now: Date(), customStart: start, customEnd: end)
    let curProvider = provider
    let curModel = model
    let curAccount = account
    let curHost = hostFilter
    let curSortKey = sortKey
    let curSortAsc = sortAscending
    let curPage = page
    let curPageSize = prefs.pageSize
    let bindings = prefs.bindings
    let currentHints = hints
    let excluded = excludedEventProviders
    pageTask = Task {
      do {
        let reqPage = try await store.requestsPage(
          from: from, to: to,
          provider: curProvider, model: curModel, account: curAccount, host: curHost,
          excludedProviders: excluded,
          sortKey: curSortKey, ascending: curSortAsc, page: curPage, pageSize: curPageSize,
          bindings: bindings, hints: currentHints)
        guard !Task.isCancelled, isMainWindowOpen, rev == pageRevision else { return }
        requestsPage = reqPage
        if page != reqPage.page { page = reqPage.page }
      } catch {
        if !Task.isCancelled, rev == pageRevision {
          scanError = "分页查询失败，保留上次数据"
        }
      }
    }
  }

  @discardableResult
  func assignSession(_ session: String, provider: String, account label: String)
    -> LocalConfig.SessionAttributionResult
  {
    guard !session.isEmpty else { return .rejected }
    let key = provider + "|" + session
    let result = LocalConfig.resolveSessionAttribution(label)
    switch result {
    case .cleared:
      prefs.bindings.removeValue(forKey: key)
    case .assigned(let safe):
      prefs.bindings[key] = safe
    case .rejected:
      note = "别名不能包含邮箱、凭据或控制字符（最多 64 字）"
      return .rejected
    }
    Task { await reload() }
    return result
  }

  func resetBuiltinPrices() {
    prefs.prices.removeAll()
    if store != nil {
      Task { await reload() }
    } else {
      recomputeAnalyticsFromMemory()
    }
  }

  func syncRemotePricingAndRate(manual: Bool = true) async {
    guard !syncingPricing else { return }
    guard let store else {
      if manual { note = "本地数据库不可用，无法保存价格" }
      return
    }
    syncingPricing = true
    defer { syncingPricing = false }
    do {
      let snapshot = try await RemotePricing.fetch(
        previous: syncedPricing, fallbackRate: prefs.manualUsdToCnyRate)
      try await store.saveRemotePricing(snapshot)
      syncedPricing = snapshot
      await reload()
      note = "已同步 \(snapshot.prices.count) 个模型价格，汇率来源为\(snapshot.rateSource)"
    } catch {
      if manual { note = "价格同步失败，已保留原有价格和汇率。\(error.localizedDescription)" }
    }
  }

  func pruneExpiredHistory(manual: Bool = true) async {
    guard !pruning else { return }
    let days = prefs.retentionDays
    guard days > 0 else {
      if manual {
        lastPrunedCount = 0
        note = "已设置永久保留，无需清理"
      }
      return
    }
    guard manual || Date().timeIntervalSince(lastPruneDate) > 86400 else { return }
    guard let store else {
      if manual { note = "本地数据库不可用，无法清理历史" }
      return
    }
    pruning = true
    defer { pruning = false }
    lastPruneDate = Date()
    do {
      let count = try await store.pruneEvents(olderThanDays: days)
      lastPrunedCount = count
      if count > 0 { await reload() }
      if manual {
        note = count > 0
          ? "已清理 \(count) 条超过 \(days) 天的过期记录"
          : "没有超过保留期限的过期记录"
      }
    } catch let error as PruneCompactionError {
      lastPrunedCount = error.deletedCount
      await reload()
      if manual { note = "已清理 \(error.deletedCount) 条过期记录，但数据库压缩失败" }
    } catch {
      if manual { note = "历史清理失败。\(error.localizedDescription)" }
    }
  }

  func saveManualGeminiCookie(_ header: String) throws {
    try Vault.save(AdditionalQuota.manualHeader(header), web: true)
    hasManualGeminiCookie = true
    resetWebAttempts()
  }

  private func resetWebAttempts() {
    for slot in prefs.slots {
      let id = "web-\(slot)"
      attempts[id] = nil
      active.remove(id)
      blocked.remove(id)
      failures[id] = nil
      errors[id] = nil
    }
  }

  func clearManualGeminiCookie() throws {
    try Vault.save("", web: true)
    resetWebAttempts()
    hasManualGeminiCookie = false
  }

  func openDatabaseFolder() {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("AIUsage")
    NSWorkspace.shared.open(dir)
  }

  func exportBackup(to url: URL) async throws {
    guard let store else { throw StoreError.backupFailed }
    try await store.backup(to: url)
  }

  func clearLocalCache() async {
    resetT3()
    cacheGeneration &+= 1
    claudeGeneration &+= 1
    forecastRevision &+= 1
    quotaForecasts = [:]
    activityProfiles = [:]
    forecastHistoryCache = [:]
    poolTask?.cancel()
    poolTask = nil
    await ChromeKeyCache.shared.clear()
    attempts.removeAll()
    active.removeAll()
    failures.removeAll()
    blocked.removeAll()
    errors.removeAll()
    rawSnapshots = nil
    rawClaudeSnapshots = nil
    snapshots.removeAll()
    webSnapshots.removeAll()
    quotas.removeAll()
    guard let store else {
      note = "本地统计库不可用，无法清理持久化缓存"
      return
    }
    do {
      try await store.clearQuotaCache()
      publish()
      note = "已清理本地额度缓存与速率历史"
    } catch {
      note = "清理本地额度缓存失败"
    }
  }

  func redetectLocalConfig() async {
    if prefs.t3AgyLive { resetT3() }
    discover()
    await scan(force: true)
    if prefs.t3AgyLive { refresh(manual: false) }
  }

  func setSource(_ id: String, enabled isOn: Bool) {
    if id == "claude" {
      prefs.claudeAutoSeeded = true
    }
    if isOn {
      prefs.sources.insert(id)
      blocked.remove(id)
      failures[id] = 0
      errors[id] = nil
    } else {
      prefs.sources.remove(id)
      active.remove(id)
      errors[id] = nil
      failures[id] = nil
      blocked.remove(id)
    }
  }

  func setSlot(_ slot: Int, enabled isOn: Bool) {
    let id = "web-\(slot)"
    if isOn {
      prefs.slots.insert(slot)
      blocked.remove(id)
      failures[id] = 0
      errors[id] = nil
    } else {
      prefs.slots.remove(slot)
      active.remove(id)
      errors[id] = nil
      failures[id] = nil
      blocked.remove(id)
    }
  }

  func recomputeAnalyticsFromMemory() {
    if store != nil {
      Task { await reload() }
      return
    }
    let prices = effectivePrices
    let excluded = excludedEventProviders
    guard isMainWindowOpen || !today.isEmpty || !events.isEmpty else { return }
    let visibleToday = today.filter { !excluded.contains($0.provider) }
    let todaySnap = AnalyticsSnapshot.compute(events: visibleToday, range: .day1, prices: prices)
    todaySummary = todaySnap.summary
    todayProviders = todaySnap.providers
    todayPerf = todaySnap.perf

    guard isMainWindowOpen || !events.isEmpty else { return }
    let visibleEvents = events.filter { !excluded.contains($0.provider) }
    let allAccounts = Set(
      visibleEvents.filter { $0.provider == "Antigravity" }.map { $0.account ?? "未知" })
    let allModels = Set(visibleEvents.map(\.model))
    let allHosts = Set(visibleEvents.compactMap { ($0.host?.isEmpty == false) ? $0.host : nil })
    availableAccounts = orderedAccounts(allAccounts)
    availableModels = allModels.sorted()
    availableHosts = allHosts.sorted()
    recomputeRangeFromMemory()
  }

  private func recomputeRangeFromMemory() {
    let prices = effectivePrices
    let rows = filtered
    let snap = AnalyticsSnapshot.compute(events: rows, range: timeRange, prices: prices)
    rangeSummary = snap.summary
    modelBreakdowns = snap.models
    trendPoints = snap.trend
    performanceRows = snap.perf

    sortFilteredEvents(from: rows)
    sliceCurrentPage()
  }

  private func sortFilteredEvents(from input: [Event]? = nil) {
    let rows = input ?? filtered
    cachedSortedEvents = rows.sorted { left, right in
      let (a, b) = sortAscending ? (left, right) : (right, left)
      switch sortKey {
      case .time:
        if a.time != b.time { return a.time < b.time }
      case .input:
        if a.input != b.input { return a.input < b.input }
      case .hitRate:
        let ra = a.input > 0 ? Double(a.cached ?? 0) / Double(a.input) : -1
        let rb = b.input > 0 ? Double(b.cached ?? 0) / Double(b.input) : -1
        if ra != rb { return ra < rb }
      case .duration:
        let da = a.duration ?? -1
        let db = b.duration ?? -1
        if da != db { return da < db }
      }
      return a.id < b.id
    }
  }

  private func sliceCurrentPage() {
    let ps = max(1, prefs.pageSize)
    let totalPages = max(1, (cachedSortedEvents.count + ps - 1) / ps)
    let clampedPage = max(0, min(page, totalPages - 1))
    if page != clampedPage { page = clampedPage }
    let startIdx = clampedPage * ps
    let endIdx = min(cachedSortedEvents.count, startIdx + ps)
    let slice = startIdx < endIdx ? Array(cachedSortedEvents[startIdx..<endIdx]) : []
    requestsPage = RequestsPage(
      items: slice, totalCount: cachedSortedEvents.count, page: clampedPage, pageSize: ps)
  }
}
