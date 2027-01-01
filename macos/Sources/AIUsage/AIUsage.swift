import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

@main
struct AIUsageApp: App {
  @State private var dashboard: Dashboard
  @State private var menuTab: Popover.PopoverTab = .quota
  init() {
    if CommandLine.arguments.contains("--smoke-test") {
      print("AI Usage started")
      exit(0)
    }
    if CommandLine.arguments.contains("--audit") {
      Task.detached { await Audit.run() }
      dispatchMain()
    }
    let test = CommandLine.arguments.contains("--ui-check")
    let profile = CommandLine.arguments.contains("--idle-check")
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let d = Dashboard(isolated: test, temporary: profile ? temp : nil)
    _dashboard = State(initialValue: d)
    if test {
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1))
        await Audit.render(d)
      }
    } else if profile {
      Task { @MainActor in
        await d.scan()
        print("loaded", d.events.count)
        try? await Task.sleep(for: .seconds(12))
        try? FileManager.default.removeItem(at: temp)
        NSApp.terminate(nil)
      }
    } else {
      d.boot()
    }
  }
  var body: some Scene {
    MenuBarExtra {
      // MenuBarExtra sizes its panel from the root view. Keep the measured
      // scroll height across openings instead of remounting a placeholder.
      Popover(tab: $menuTab).environment(dashboard)
    } label: {
      MenuLabel().environment(dashboard)
    }.menuBarExtraStyle(.window)
    Window("AI Usage", id: "dashboard") {
      MainWindowContent { MainView() }.environment(dashboard)
        .onReceive(
          NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        ) { _ in
          dashboard.tick()
        }
        .onOpenURL { url in
          guard url.scheme == "aiusage" else { return }
          dashboard.section = .quota
          if let host = url.host, dashboard.enabled.contains(host) {
            dashboard.prefs.selected = host
            dashboard.prefs.window = ""
          }
        }
    }.defaultSize(width: 1280, height: 840).defaultLaunchBehavior(.suppressed)
  }
}

// SwiftUI retains closed scene hosts for reuse. Keep only the outer view and
// its last size while hidden, so reopening can rebuild the content in place.
private struct MainWindowContent<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var mounted = true
  @State private var size: CGSize = .zero

  var body: some View {
    ZStack {
      if mounted {
        content().onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
      } else {
        Color.clear.frame(width: size.width, height: size.height)
      }
    }
    .onAppear { mounted = true }
    .onDisappear { mounted = false }
  }
}

enum Audit {
  // Exercise actual SwiftUI layout off screen with realistic V0.5 synthetic data (no real user data).
  @MainActor static func render(_ d: Dashboard) async {
    let now = Date()
    d.now = now
    d.lastScan = now
    d.prefs.sources = ["codex", "claude", "agy", "deepseek"]
    d.prefs.slots = [0, 1]
    d.prefs.menuProviders = ["codex", "claude", "agy", "web", "deepseek"]
    d.prefs.menuDisplayMode = .multiProvider
    d.prefs.showQuotaRail = true
    d.prefs.activeAgyAccount = "agy"
    d.prefs.activeClaudeAccount = "claude-main"
    d.prefs.enableThirdPartyFallback = true
    d.prefs.autoSupplementHistory = false
    d.prefs.prices = [
      Price(
        model: "claude-sonnet-4-6", input: 2.80, read: 0.28, write: 3.50, output: 14.00,
        currency: "USD", isBuiltin: false)
    ]
    d.discoveredConfigPath = "~/.ai-usage/monitor.config.json"
    d.openCodexFallbackActive = true
    d.openCodexStatusText = "已就绪 · DeepSeek 降级可用"
    d.ccSwitchFallbackStatusText = "已就绪 · 仅只读读取"
    var scanReport = Scan()
    scanReport.counts = ["Codex": 24, "Claude Code": 14, "Antigravity": 18]
    scanReport.errors = ["Codex": 0, "Claude Code": 0, "Antigravity": 0]
    scanReport.changes = 12
    d.report = scanReport

    d.quotas = [
      Quota(
        "codex", "Codex", "ChatGPT · Plus",
        [
          Bucket(
            "5h", 66, now.addingTimeInterval(9240),
            burnRatePerHour: 14.2, estimatedDepletion: now.addingTimeInterval(16200)),
          Bucket("7d", 36, now.addingTimeInterval(432000)),
        ],
        time: now, sourceTag: "实时 OAuth"),
      Quota(
        "claude-main", "Claude Code", "主号 · Pro",
        [
          Bucket(
            "5h", 78, now.addingTimeInterval(10800),
            burnRatePerHour: 6.4, estimatedDepletion: now.addingTimeInterval(43800)),
          Bucket("7d", 62, now.addingTimeInterval(388800)),
        ],
        time: now.addingTimeInterval(-180), sourceTag: "本地缓存", accountId: "main",
        accountLabel: "主号"),
      Quota(
        "agy", "Antigravity", "主号 · 实时 CLI",
        [
          Bucket(
            "Gemini · 每周", 59, now.addingTimeInterval(410400),
            burnRatePerHour: 1.6, estimatedDepletion: now.addingTimeInterval(132000)),
          Bucket(
            "Gemini · 5 小时", 72, now.addingTimeInterval(11520),
            burnRatePerHour: 11.4, estimatedDepletion: now.addingTimeInterval(22700)),
          Bucket("Claude / GPT · 每周", 13, now.addingTimeInterval(432000)),
          Bucket(
            "Claude / GPT · 5 小时", 34, now.addingTimeInterval(8820),
            burnRatePerHour: 16.5, estimatedDepletion: now.addingTimeInterval(7400)),
        ],
        time: now, sourceTag: "实时 CLI", accountId: "main", accountLabel: "主号"),
      Quota(
        "manager-alt", "Antigravity", "小号 · Manager 快照",
        [
          Bucket("Gemini · 每周", 88, now.addingTimeInterval(536400)),
          Bucket(
            "Gemini · 5 小时", 94, now.addingTimeInterval(16800),
            burnRatePerHour: 4.2, estimatedDepletion: now.addingTimeInterval(80400)),
          Bucket("Claude / GPT · 每周", 91, now.addingTimeInterval(558000)),
          Bucket("Claude / GPT · 5 小时", 82, now.addingTimeInterval(8100)),
        ],
        time: now.addingTimeInterval(-1680), sourceTag: "AM 快照", accountId: "alt",
        accountLabel: "小号"),
      Quota(
        "agy-a3", "Antigravity", "三号 · T3 实时",
        [
          Bucket("Gemini · 每周", 76, now.addingTimeInterval(468000)),
          Bucket(
            "Gemini · 5 小时", 64, now.addingTimeInterval(13800),
            burnRatePerHour: 7.5, estimatedDepletion: now.addingTimeInterval(30600)),
          Bucket("Claude / GPT · 每周", 81, now.addingTimeInterval(492000)),
          Bucket(
            "Claude / GPT · 5 小时", 58, now.addingTimeInterval(10200),
            burnRatePerHour: 9.8, estimatedDepletion: now.addingTimeInterval(21300)),
        ],
        time: now.addingTimeInterval(-360), sourceTag: "T3 实时", accountId: "a3",
        accountLabel: "三号"),
      Quota(
        "web-0", "Gemini Web", "主号 · Pro",
        [
          Bucket(
            "5h", 88, now.addingTimeInterval(8640),
            burnRatePerHour: 8.6, estimatedDepletion: now.addingTimeInterval(36800)),
          Bucket("7d", 74, now.addingTimeInterval(345600)),
        ],
        time: now.addingTimeInterval(-240), sourceTag: "Chrome Cookie", accountId: "main",
        accountLabel: "主号"),
      Quota(
        "web-1", "Gemini Web", "小号 · Pro",
        [
          Bucket("5h", 96, now.addingTimeInterval(14400)),
          Bucket("7d", 91, now.addingTimeInterval(498000)),
        ],
        time: now.addingTimeInterval(-240), sourceTag: "Chrome Cookie", accountId: "alt",
        accountLabel: "小号"),
      Quota(
        "deepseek", "DeepSeek", "可用 · CNY 42.80（赠送 4.80，充值 38.00） · USD 3.15", [],
        time: now.addingTimeInterval(-120), sourceTag: "OpenCodex 降级"),
    ]

    let specs: [(provider: String, model: String, account: String?, baseIn: Int, hitRatio: Double, baseOut: Int, ttft: Int, dur: Int)] = [
      ("Codex", "gpt-5.3-codex", "主号", 32_000, 0.84, 1_450, 520, 2_850),
      ("Codex", "gpt-5.4", "主号", 26_500, 0.78, 1_280, 610, 3_420),
      ("Claude Code", "claude-opus-4-6", "主号", 34_200, 0.86, 1_580, 680, 3_240),
      ("Claude Code", "claude-sonnet-4-6", "主号", 24_600, 0.81, 1_310, 540, 2_490),
      ("Antigravity", "gemini-2.5-pro", "主号", 28_400, 0.75, 1_620, 710, 3_680),
      ("Antigravity", "claude-sonnet-4-6", "小号", 21_000, 0.72, 1_190, 890, 4_150),
      ("Antigravity", "gemini-2.5-flash", "三号", 18_200, 0.79, 980, 440, 1_960),
      ("DeepSeek", "deepseek-reasoner", nil, 15_800, 0.68, 1_840, 1_140, 6_250),
      ("DeepSeek", "deepseek-chat", nil, 9_600, 0.62, 690, 480, 2_120),
    ]

    var sampleEvents: [Event] = []
    sampleEvents.reserveCapacity(70)
    for i in 0..<70 {
      let spec = specs[i % specs.count]
      let jitter = (i * 1_373) % 9_000
      let isMegaTodaySample = (i == 0)
      let input = isMegaTodaySample ? 162_590_000 : (spec.baseIn + jitter)
      let ratioShift = Double((i % 5) - 2) * 0.03
      let ratio = min(0.95, max(0.35, spec.hitRatio + ratioShift))
      let cached = Int(Double(input) * ratio)
      let output = isMegaTodaySample ? 1_450_000 : (spec.baseOut + ((i * 211) % 720))
      let secondsAgo: Double =
        i < 12 ? Double(i * 120 + 45) : Double(i - 10) * 2.35 * 3600
      var e = Event.sample(index: i)
      e.id = "audit-\(i)"
      e.time = now.addingTimeInterval(-secondsAgo)
      e.provider = spec.provider
      e.model = spec.model
      e.session = String(format: "ses_%02x9f4a%02x", i % 6, (i * 7) % 255)
      e.input = input
      e.cached = cached
      e.output = output
      if isMegaTodaySample {
        e.write = 420_000
        e.reasoning = 680_000
      }
      e.account = spec.account
      e.first = spec.ttft + (i % 7) * 45
      e.duration = spec.dur + (i % 9) * 380
      e.status = (i == 19) ? 429 : 200
      e.source = "native"
      sampleEvents.append(e)
    }
    let cal = Calendar.current
    let sampleToday = sampleEvents.filter { cal.isDate($0.time, inSameDayAs: now) }

    let syntheticSyncedPricing = RemotePricingSnapshot(
      prices: [
        Price(
          model: "gpt-5.3-codex", input: 1.50, read: 0.15, write: 0, output: 6.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "gemini-2.5-pro", input: 1.25, read: 0.31, write: 0, output: 10.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "deepseek-reasoner", input: 0.55, read: 0.14, write: 0, output: 2.19,
          currency: "USD", isBuiltin: true),
        Price(
          model: "gpt-4o", input: 2.50, read: 1.25, write: 0, output: 10.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "gpt-4o-mini", input: 0.15, read: 0.075, write: 0, output: 0.60,
          currency: "USD", isBuiltin: true),
        Price(
          model: "claude-opus-4-6", input: 15.00, read: 1.50, write: 18.75, output: 75.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "claude-3-7-sonnet", input: 3.00, read: 0.30, write: 3.75, output: 15.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "mistral-large-latest", input: 2.00, read: 0.0, write: 0, output: 6.00,
          currency: "USD", isBuiltin: true),
        Price(
          model: "qwen3-coder-plus", input: 0.80, read: 0.20, write: 0, output: 3.20,
          currency: "USD", isBuiltin: true),
      ],
      usdToCnyRate: 7.20,
      rateSource: "ECB 央行汇率",
      pricingSource: "LiteLLM 公开价目",
      updatedAt: now.addingTimeInterval(-900)
    )
    d.syncedPricing = syntheticSyncedPricing

    func makeIsolatedDashboard(
      section: SectionID?, appearance: String, uiScale: UIScale = .standard,
      includeDeepSeek: Bool = true, displayCurrency: DisplayCurrency = .usd,
      popoverShowAllAgy: Bool = false, providerFilter: String = ""
    ) -> Dashboard {
      let fresh = Dashboard(isolated: true)
      fresh.now = now
      fresh.lastScan = now
      fresh.prefs.sources = includeDeepSeek ? ["codex", "claude", "agy", "deepseek"] : ["codex", "claude", "agy"]
      fresh.prefs.slots = [0, 1]
      fresh.prefs.menuProviders = ["codex", "claude", "agy", "web", "deepseek"]
      fresh.prefs.menuDisplayMode = .multiProvider
      fresh.prefs.showQuotaRail = true
      fresh.prefs.activeAgyAccount = "agy"
      fresh.prefs.activeClaudeAccount = "claude-main"
      fresh.prefs.appearance = appearance
      fresh.prefs.uiScale = uiScale
      fresh.prefs.displayCurrency = displayCurrency
      fresh.prefs.manualUsdToCnyRate = 7.20
      fresh.prefs.autoSyncPricingAndFX = true
      fresh.prefs.retentionDays = 180
      fresh.prefs.popoverShowAllAgyAccounts = popoverShowAllAgy
      fresh.prefs.enableThirdPartyFallback = true
      fresh.prefs.autoSupplementHistory = false
      fresh.prefs.prices = d.prefs.prices
      fresh.syncedPricing = syntheticSyncedPricing
      fresh.discoveredConfigPath = d.discoveredConfigPath
      fresh.openCodexFallbackActive = d.openCodexFallbackActive
      fresh.openCodexStatusText = d.openCodexStatusText
      fresh.ccSwitchFallbackStatusText = d.ccSwitchFallbackStatusText
      fresh.report = d.report
      fresh.quotas = includeDeepSeek ? d.quotas : d.quotas.filter { $0.id != "deepseek" }
      fresh.section = section
      fresh.provider = providerFilter
      fresh.events = sampleEvents
      fresh.today = sampleToday
      fresh.usedModelNames = Set(sampleEvents.map(\.model))
      fresh.recomputeAnalyticsFromMemory()
      return fresh
    }

    func capture(
      section: SectionID?, filename: String, appearance: String, width: CGFloat, height: CGFloat,
      uiScale: UIScale = .standard, includeDeepSeek: Bool = true,
      displayCurrency: DisplayCurrency = .usd, popoverTab: Popover.PopoverTab = .quota,
      popoverShowAllAgy: Bool = false, providerFilter: String = "",
      timelineScale: QuotaWindowScale = .weekly
    ) async {
      let isolated = makeIsolatedDashboard(
        section: section, appearance: appearance, uiScale: uiScale,
        includeDeepSeek: includeDeepSeek, displayCurrency: displayCurrency,
        popoverShowAllAgy: popoverShowAllAgy, providerFilter: providerFilter)
      let root: AnyView = {
        if section == nil {
          return AnyView(Popover(tab: .constant(popoverTab)))
        }
        if section == .timeline && timelineScale != .weekly {
          return AnyView(
            ScrollView {
              QuotaWindowWorkspace(initialScale: timelineScale)
                .padding(20)
            }
            .background(AppTheme.windowBackground)
          )
        }
        return AnyView(MainView())
      }()
      let view = NSHostingView(rootView: root.environment(isolated))
      let size = NSSize(width: width, height: height)
      let w = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.titled, .resizable],
        backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
      w.contentView = view
      view.frame = NSRect(origin: .zero, size: size)
      try? await Task.sleep(for: .milliseconds(180))
      view.layoutSubtreeIfNeeded()
      guard view.bounds.width > 0, view.bounds.height > 0,
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else { exit(2) }
      view.cacheDisplay(in: view.bounds, to: image)
      if let path = ProcessInfo.processInfo.environment["AIUSAGE_CHECK_OUTPUT"] {
        let dest = URL(fileURLWithPath: path).appendingPathComponent(filename + ".png")
        try? image.representation(using: .png, properties: [:])?.write(to: dest)
      }
      print("Rendered", filename, image.pixelsWide, image.pixelsHigh)
      w.close()
    }

    func captureMenuBarPreview(filename: String, scheme: ColorScheme) async {
      let isolated = makeIsolatedDashboard(section: nil, appearance: scheme == .dark ? "dark" : "light")
      let preview = HStack {
        Spacer()
        MenuLabel().environment(isolated).environment(\.colorScheme, scheme)
        Spacer()
      }
      .padding(.horizontal, 16)
      .frame(width: 360, height: 34)
      .background(scheme == .dark ? Color(red: 0.11, green: 0.12, blue: 0.15) : Color(red: 0.93, green: 0.94, blue: 0.96))

      let renderer = ImageRenderer(content: preview)
      renderer.scale = 2.0
      if let cg = renderer.cgImage,
        let path = ProcessInfo.processInfo.environment["AIUSAGE_CHECK_OUTPUT"]
      {
        let rep = NSBitmapImageRep(cgImage: cg)
        let dest = URL(fileURLWithPath: path).appendingPathComponent(filename + ".png")
        try? rep.representation(using: .png, properties: [:])?.write(to: dest)
        print("Rendered", filename, rep.pixelsWide, rep.pixelsHigh)
      }
    }

    // 1. CC Switch-style compact Popover renders (zero-scroll first screen verification)
    await capture(
      section: nil, filename: "popover", appearance: "dark", width: 404, height: 572,
      uiScale: .standard, popoverTab: .quota)
    await capture(
      section: nil, filename: "popover-window", appearance: "dark", width: 404, height: 572,
      uiScale: .standard, popoverTab: .window)
    await capture(
      section: nil, filename: "popover-usage", appearance: "dark", width: 404, height: 552,
      uiScale: .standard, popoverTab: .today)
    await capture(
      section: nil, filename: "popover-all-agy", appearance: "dark", width: 404, height: 760,
      uiScale: .standard, popoverTab: .quota, popoverShowAllAgy: true)
    await capture(
      section: nil, filename: "popover-light", appearance: "light", width: 404, height: 572,
      uiScale: .standard, popoverTab: .quota)

    // 2. Main window renders (Standard macOS HIG primary baseline)
    for item in SectionID.allCases {
      await capture(
        section: item, filename: item.rawValue, appearance: "dark", width: 1280, height: 840,
        uiScale: .standard)
    }

    // 3. Global Currency CNY, Antigravity sub-filter, and full Settings scroll-free audit renders
    await capture(
      section: .home, filename: "总览-cny", appearance: "dark", width: 1280, height: 840,
      uiScale: .standard, displayCurrency: .cny)
    await capture(
      section: .home, filename: "总览-agy", appearance: "dark", width: 1280, height: 840,
      uiScale: .standard, providerFilter: "Antigravity")
    await capture(
      section: .home, filename: "总览-light", appearance: "light", width: 1280, height: 840,
      uiScale: .standard, includeDeepSeek: false)
    await capture(
      section: .timeline, filename: "额度窗口-light", appearance: "light", width: 1280, height: 840,
      uiScale: .standard)
    await capture(
      section: .timeline, filename: "额度窗口-5h", appearance: "dark", width: 1280, height: 840,
      uiScale: .standard, timelineScale: .fiveHour)
    await capture(
      section: .settings, filename: "设置-full", appearance: "dark", width: 1280, height: 2200,
      uiScale: .standard)

    // 4. Multi-provider MenuBar single-image strip verification (new official SVGs)
    await captureMenuBarPreview(filename: "menubar-multi-dark", scheme: .dark)
    await captureMenuBarPreview(filename: "menubar-multi-light", scheme: .light)

    NSApp.terminate(nil)
  }

  static func run() async {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
      let store = try Store(directory: temp)
      defer { try? FileManager.default.removeItem(at: temp) }
      let home = FileManager.default.homeDirectoryForCurrentUser
      let scan = try await store.scan(home: home)
      let first = try await store.events(from: .distantPast, to: .distantFuture)
      let again = try await store.scan(home: home)
      print(
        "Files", scan.counts, "errors", scan.errors, "records", first.count, "replay changes",
        again.changes)
      let start = Date(timeIntervalSince1970: 1_797_436_800)
      let end = Date(timeIntervalSince1970: 1_797_696_000)
      let rows = first.filter { $0.time >= start && $0.time < end }
      for key in ["Codex", "DeepSeek", "Antigravity"] {
        let summary = Summary(rows.filter { $0.provider == key })
        print(key, summary.count, summary.input, summary.hits, summary.output)
      }
      if CommandLine.arguments.contains("--compare") {
        let reference = try History.read(
          oc: home.appendingPathComponent(".opencodex/usage.jsonl"),
          cc: home.appendingPathComponent(".cc-switch/cc-switch.db"))
        for key in ["Codex", "DeepSeek", "Antigravity"] {
          let subset = reference.filter {
            $0.provider == key && $0.time >= start && $0.time < end && ($0.status ?? 200) == 200
          }
          let report = try await store.history(subset, commit: false)
          print(key, report.summary)
        }
      }
      if CommandLine.arguments.contains("--live") {
        for id in ["codex", "agy"] {
          do {
            let q = try await (id == "agy" ? LiveQuota.agy() : LiveQuota.codex())
            print(
              id, "windows", q.buckets.count, "resets", q.buckets.filter { $0.reset != nil }.count)
          } catch { print(id, "unavailable") }
        }
      }
    } catch {
      print("Audit failed:", type(of: error))
      exit(1)
    }
    exit(0)
  }
}

// Opt-in packaged-app check. Uses the normal dashboard, store and refresh schedule.
@MainActor enum WindowCheck {
  static let enabled = CommandLine.arguments.contains("--window-check")
  private static var started = false

  static func start(_ dashboard: Dashboard, open: OpenWindowAction) {
    guard enabled, !started else { return }
    started = true
    Task {
      func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
      @MainActor func sample(_ label: String) {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
          $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
          }
        }
        guard rc == 0 else { exit(2) }
        print(label, "bytes", info.ri_phys_footprint, "peak", info.ri_lifetime_max_phys_footprint,
          "main", dashboard.isMainWindowOpen, "popover", dashboard.isPopoverOpen,
          "page", dashboard.requestsPage.items.count)
      }
      @MainActor func statusButton(_ view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for subview in view.subviews {
          if let button = statusButton(subview) { return button }
        }
        return nil
      }
      await pause(4000)
      sample("initial")
      for cycle in 1...3 {
        guard let button = NSApp.windows.compactMap({ $0.contentView.flatMap { statusButton($0) } }).first
        else { exit(5) }
        button.performClick(nil)
        await pause(600)
        sample("menu-\(cycle)")
        guard dashboard.isPopoverOpen else { exit(6) }
        button.performClick(nil)
        await pause(400)
        guard !dashboard.isPopoverOpen else { exit(7) }
        dashboard.section = .home
        open(id: "dashboard")
        await pause(1400)
        guard dashboard.isMainWindowOpen,
          let window = NSApp.windows.first(where: {
            $0.isVisible && $0.frame.width >= 1080 && $0.styleMask.contains(.closable)
          })
        else {
          print("Missing dashboard", NSApp.windows.map { String(describing: type(of: $0)) })
          exit(3)
        }
        for section in [SectionID.quota, .analysis, .requests, .speed, .home] {
          dashboard.section = section
          await pause(600)
        }
        sample("open-\(cycle)")
        window.performClose(nil)
        await pause(3000)
        sample("closed-\(cycle)")
        guard !window.isVisible, !dashboard.isMainWindowOpen else { exit(4) }
      }
      await pause(12000)
      sample("settled")
      NSApp.terminate(nil)
    }
  }
}
