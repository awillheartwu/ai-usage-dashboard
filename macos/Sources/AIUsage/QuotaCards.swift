import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - Helpers for Quota Cards

private func extractPlanBadge(from detail: String) -> String? {
  let parts = detail.components(separatedBy: "·").map {
    $0.trimmingCharacters(in: .whitespacesAndNewlines)
  }.filter { !$0.isEmpty }
  if parts.count >= 2 { return parts.last }
  let lower = detail.lowercased()
  if lower.contains("pro") { return "Pro" }
  if lower.contains("plus") { return "Plus" }
  if lower.contains("team") { return "Team" }
  if lower.contains("ultra") { return "Ultra" }
  return nil
}

private func agyAccountDisplayName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  if quota.id == "agy" { return "主号" }
  if quota.id.hasPrefix("manager-") {
    let prefix = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces)
    if let prefix, !prefix.isEmpty { return prefix }
  }
  return "账号 \(index + 1)"
}

private func agySourceTag(_ quota: Quota) -> (text: String, tone: BadgeTone) {
  if let tag = quota.sourceTag, !tag.isEmpty {
    if tag.contains("实时") || tag.contains("CLI") { return (tag, .green) }
    if tag.contains("AM") || tag.contains("Manager") || tag.contains("降级") { return (tag, .indigo) }
    return (tag, .neutral)
  }
  if quota.id.hasPrefix("manager-") { return ("AM 快照", .indigo) }
  return ("实时 CLI", .green)
}

private func deepSeekSourceTag(_ quota: Quota?) -> (text: String, tone: BadgeTone) {
  if let tag = quota?.sourceTag, !tag.isEmpty {
    let lower = tag.lowercased()
    if lower.contains("opencodex") || lower.contains("cc switch") || tag.contains("降级") {
      return (tag, .blue)
    }
    if tag.contains("Keychain") || tag.contains("钥匙串") {
      return (tag, .neutral)
    }
    return (tag, .teal)
  }
  return ("Keychain", .neutral)
}

private func geminiAccountName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  let first = quota.detail.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? ""
  if !first.isEmpty {
    if first == "账号槽位 0" { return "主号" }
    if first == "账号槽位 1" { return "小号" }
    return first
  }
  return index == 0 ? "主号" : "小号 \(index)"
}

private func geminiSourceTag(_ quotas: [Quota], mode: GeminiWebMode) -> String {
  if let tag = quotas.first(where: { !($0.sourceTag ?? "").isEmpty })?.sourceTag {
    return tag
  }
  if quotas.contains(where: { $0.id.hasPrefix("cache-") }) { return "Web 快照" }
  switch mode {
  case .chromeAuto: return "Chrome Cookie"
  case .manualCookie: return "手动 Cookie"
  case .webKitFallback: return "WebKit 会话"
  }
}

@MainActor
private func isQuotaStale(_ q: Quota, d: Dashboard) -> Bool {
  if q.isStale { return true }
  return d.now.timeIntervalSince(q.time) > 2.2 * d.interval(q.id)
}

// MARK: - 1. Codex Quota Card

struct CodexQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var compactMode: Bool = false

  var body: some View {
    let q = d.codexQuota
    let isLoading = d.active.contains("codex")
    let error = d.errors["codex"]

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 9 : 11, factor: uiScale)) {
        HStack(spacing: 8) {
          ProviderLogo(brand: .codex, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
          Text("Codex")
            .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          if let q, let plan = extractPlanBadge(from: q.detail) {
            BadgePill(text: plan, tone: .teal)
          }
          Spacer(minLength: 4)
          if isLoading {
            ProgressView().controlSize(.mini)
          } else if let q {
            if isQuotaStale(q, d: d) {
              Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: scaled(12.5, factor: uiScale)))
                .foregroundStyle(AppTheme.amberText)
                .help("上次观测已过期")
            }
            Text(q.time, style: .time)
              .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }

        if let q, !q.buckets.isEmpty {
          VStack(alignment: .leading, spacing: scaled(compactMode ? 8 : 10, factor: uiScale)) {
            ForEach(Array(orderedBuckets(q.buckets).enumerated()), id: \.offset) { _, b in
              let displayPct = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
              let secondaryPct = Int((d.prefs.used ? b.remaining : 100 - b.remaining).rounded())
              let primarySuffix = d.prefs.used ? "已用" : "剩余"
              let secondaryPrefix = d.prefs.used ? "剩余" : "已用"
              let isLow = b.remaining <= d.prefs.threshold

              VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                  Text("\(shortWindowLabel(b.name)) 窗口")
                    .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
                  Spacer()
                  Text("\(displayPct)% \(primarySuffix)")
                    .font(.system(size: scaled(13, factor: uiScale), weight: .semibold).monospacedDigit())
                    .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
                }

                QuotaProgressBar(
                  remaining: b.remaining, brand: .codex, threshold: d.prefs.threshold,
                  height: compactMode ? 6.5 : 7,
                  timeMarkerFraction: elapsedTimeRatio(for: b, now: d.now))

                HStack(spacing: 6) {
                  Text("\(secondaryPrefix) \(secondaryPct)%")
                    .foregroundStyle(AppTheme.textTertiary)
                  Text("·").foregroundStyle(AppTheme.textTertiary)
                  if b.reset != nil {
                    Text("\(countdown(b.reset, now: d.now)) 后重置")
                      .foregroundStyle(AppTheme.amberText)
                      .fontWeight(.medium)
                  } else {
                    Text("重置时间未知")
                      .foregroundStyle(AppTheme.textTertiary)
                  }
                  Spacer()
                }
                .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())

                if let burn = burnRateText(b, now: d.now) {
                  HStack(spacing: 5) {
                    Image(systemName: "bolt.fill")
                      .font(.system(size: scaled(10.5, factor: uiScale)))
                    Text(burn)
                      .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium).monospacedDigit())
                  }
                  .foregroundStyle(AppTheme.tealText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3.5)
                  .background(AppTheme.tealSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
              }
            }
          }
        } else if let error {
          QuotaErrorRow(message: error)
        } else {
          QuotaPlaceholderRow(text: isLoading ? "正在查询 Codex 额度…" : "等待首次刷新（未观测到额度快照）")
        }

        if let error, q != nil {
          QuotaErrorRow(message: error)
        }
      }
    }
  }
}

// MARK: - 2. Antigravity Quota Card (with Inline Account Switcher)

struct AntigravityQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var fixedQuota: Quota? = nil
  var compactMode: Bool = false

  private var accounts: [Quota] {
    if let fixedQuota { return [fixedQuota] }
    return d.agyAccountQuotas
  }

  private var selectedAccount: Quota? {
    if let fixedQuota { return fixedQuota }
    guard !accounts.isEmpty else { return nil }
    let target = d.prefs.activeAgyAccount
    if !target.isEmpty {
      if let hit = accounts.first(where: { $0.id == target || $0.accountId == target || $0.accountLabel == target }) {
        return hit
      }
    }
    return accounts.first
  }

  var body: some View {
    let q = selectedAccount
    let isLoading = d.active.contains("agy")
    let error = d.errors["agy"]

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 9 : 11, factor: uiScale)) {
        HStack(spacing: 7) {
          ProviderLogo(brand: .agy, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
          Text("Antigravity")
            .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
          if let q {
            let tag = agySourceTag(q)
            BadgePill(text: tag.text, tone: tag.tone, compact: compactMode)
          }
          Spacer(minLength: 4)

          if fixedQuota == nil && accounts.count > 1 {
            HStack(spacing: 2) {
              ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
                let active = acc.id == q?.id
                Button {
                  d.prefs.activeAgyAccount = acc.id
                } label: {
                  Text(agyAccountDisplayName(acc, index: idx))
                    .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                      active ? AppTheme.segmentActive : Color.clear,
                      in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    )
                    .plainHitTarget(cornerRadius: 5.5, showHoverEffect: !active)
                }
                .buttonStyle(.plain)
              }
            }
            .padding(2.5)
            .background(AppTheme.segmentTrack, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
            )
          } else if let fixedQuota {
            BadgePill(text: agyAccountDisplayName(fixedQuota, index: 0), tone: .neutral)
          }

          if isLoading {
            ProgressView().controlSize(.mini)
          } else if let q {
            if isQuotaStale(q, d: d) {
              Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: scaled(12.5, factor: uiScale)))
                .foregroundStyle(AppTheme.amberText)
                .help("快照已过期")
            }
            Text(q.time, style: .time)
              .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }

        if let q, !q.buckets.isEmpty {
          let split = splitAgyBuckets(q.buckets)
          if !split.gemini.isEmpty && !split.claude.isEmpty {
            HStack(alignment: .top, spacing: 12) {
              agyColumn(title: "Gemini Models", buckets: split.gemini)
              Rectangle().fill(AppTheme.borderSoft).frame(width: 1)
              agyColumn(title: "Claude / GPT", buckets: split.claude)
            }
          } else {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(Array(orderedBuckets(q.buckets).enumerated()), id: \.offset) { _, b in
                compactBucketRow(bucket: b, label: shortWindowLabel(b.name), brand: .agy)
              }
            }
          }
        } else if let error {
          QuotaErrorRow(message: error)
        } else {
          QuotaPlaceholderRow(text: isLoading ? "正在读取 Antigravity 额度…" : "等待首次刷新（未观测到额度快照）")
        }

        if let error, q != nil {
          QuotaErrorRow(message: error)
        }
      }
    }
  }

  private func agyColumn(title: String, buckets: [Bucket]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.system(size: scaled(12, factor: uiScale), weight: .semibold))
        .foregroundStyle(AppTheme.textSecondary)
      ForEach(Array(buckets.enumerated()), id: \.offset) { _, b in
        compactBucketRow(bucket: b, label: shortWindowLabel(b.name), brand: .agy)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func compactBucketRow(bucket b: Bucket, label: String, brand: ProviderBrand) -> some View {
    let val = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
    let isLow = b.remaining <= d.prefs.threshold
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(label)
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text("\(val)%")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold).monospacedDigit())
          .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
      }
      QuotaProgressBar(
        remaining: b.remaining, brand: brand, threshold: d.prefs.threshold, height: 6.5,
        timeMarkerFraction: elapsedTimeRatio(for: b, now: d.now))
      Text(
        b.remaining >= 99.5 && b.reset == nil
          ? "满额可用"
          : (b.reset != nil ? "\(countdown(b.reset, now: d.now)) 后重置" : "剩余额度")
      )
      .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())
      .foregroundStyle(AppTheme.textTertiary)
      .lineLimit(1)

      if let burn = burnRateText(b, now: d.now) {
        HStack(spacing: 4) {
          Image(systemName: "bolt.fill")
            .font(.system(size: scaled(9.5, factor: uiScale)))
          Text(burn)
            .font(.system(size: scaled(11, factor: uiScale), weight: .medium).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.84)
        }
        .foregroundStyle(brand.textColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(brand.softColor, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
      }
    }
  }
}

// MARK: - 3. Gemini Web Quota Card (Side-by-Side Multi-Account Layout)

struct GeminiWebQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var compactMode: Bool = false

  var body: some View {
    let list = d.geminiWebQuotas
    let webIds = d.enabled.filter { $0.hasPrefix("web-") }
    let isLoading = webIds.contains { d.active.contains($0) }
    let firstError = webIds.compactMap { d.errors[$0] }.first
    let latestTime = list.map(\.time).max()

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 9 : 11, factor: uiScale)) {
        HStack(spacing: 8) {
          ProviderLogo(brand: .gemini, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
          Text("Gemini 网页")
            .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          BadgePill(text: geminiSourceTag(list, mode: d.prefs.geminiMode), tone: .blue, compact: compactMode)
          Spacer(minLength: 4)
          if isLoading {
            ProgressView().controlSize(.mini)
          } else if let latestTime {
            Text(latestTime, style: .time)
              .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }

        if !list.isEmpty {
          let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: min(2, list.count))
          LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(Array(list.enumerated()), id: \.element.id) { idx, acc in
              HStack(alignment: .top, spacing: 0) {
                if idx % 2 == 1 {
                  Rectangle()
                    .fill(AppTheme.borderSoft)
                    .frame(width: 1)
                    .padding(.trailing, 11)
                }
                VStack(alignment: .leading, spacing: 8) {
                  HStack(spacing: 6) {
                    Text(geminiAccountName(acc, index: idx))
                      .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
                      .foregroundStyle(AppTheme.textPrimary)
                      .lineLimit(1)
                    Spacer()
                    if let tier = extractPlanBadge(from: acc.detail) {
                      BadgePill(text: tier, tone: .neutral, compact: true)
                    }
                  }
                  ForEach(Array(orderedBuckets(acc.buckets).enumerated()), id: \.offset) { _, b in
                    let val = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
                    let isLow = b.remaining <= d.prefs.threshold
                    VStack(alignment: .leading, spacing: 4) {
                      HStack {
                        Text(shortWindowLabel(b.name))
                          .font(.system(size: scaled(12, factor: uiScale)))
                          .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text("\(val)%")
                          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold).monospacedDigit())
                          .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
                      }
                      QuotaProgressBar(
                        remaining: b.remaining, brand: .gemini, threshold: d.prefs.threshold, height: 6.5,
                        timeMarkerFraction: elapsedTimeRatio(for: b, now: d.now))
                      Text(b.reset != nil ? "\(countdown(b.reset, now: d.now)) 后重置" : "周期内可用")
                        .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(1)
                      if let burn = burnRateText(b, now: d.now) {
                        HStack(spacing: 4) {
                          Image(systemName: "bolt.fill")
                            .font(.system(size: scaled(9.5, factor: uiScale)))
                          Text(burn)
                            .font(.system(size: scaled(11, factor: uiScale), weight: .medium).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                        }
                        .foregroundStyle(AppTheme.blueText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AppTheme.blueSoft, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                      }
                    }
                  }
                }
              }
            }
          }
        } else if let firstError {
          QuotaErrorRow(message: firstError)
        } else {
          QuotaPlaceholderRow(text: isLoading ? "正在查询 Gemini 网页额度…" : "未配置账号或等待首次刷新")
        }

        if let firstError, !list.isEmpty {
          QuotaErrorRow(message: firstError)
        }
      }
    }
  }
}

// MARK: - 4. DeepSeek Balance Card

struct DeepSeekQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var compactMode: Bool = false

  var body: some View {
    let q = d.deepSeekQuota
    let isLoading = d.active.contains("deepseek")
    let error = d.errors["deepseek"]
    let sourceTag = deepSeekSourceTag(q)

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 7 : 9, factor: uiScale)) {
        HStack(spacing: 8) {
          ProviderLogo(brand: .deepseek, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
          Text("DeepSeek")
            .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
          if let q {
            let info = DeepSeekBalanceInfo.parse(q.detail)
            StatusLED(state: info.isAvailable ? .ok : .warn)
          } else if error != nil {
            StatusLED(state: .error)
          }
          Spacer(minLength: 4)
          BadgePill(text: sourceTag.text, tone: sourceTag.tone, compact: compactMode)
          if isLoading {
            ProgressView().controlSize(.mini)
          } else if let q {
            Text(q.time, style: .time)
              .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }

        if let q {
          let info = DeepSeekBalanceInfo.parse(q.detail)
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(info.primaryAmount)
              .font(.system(size: scaled(compactMode ? 21 : 23, factor: uiScale), weight: .bold, design: .monospaced))
              .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
            Spacer()
            if !info.secondaryAmounts.isEmpty {
              Text(info.secondaryAmounts.joined(separator: " · "))
                .font(.system(size: scaled(13.5, factor: uiScale), weight: .semibold, design: .monospaced))
                .foregroundStyle(AppTheme.textSecondary)
            }
          }
          HStack {
            if let breakdown = info.breakdown {
              Text(breakdown)
                .foregroundStyle(AppTheme.textTertiary)
            } else {
              Text("API 账户实时余额")
                .foregroundStyle(AppTheme.textTertiary)
            }
            Spacer()
            Text(info.isAvailable ? "余额充足" : "余额不足")
              .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
              .fontWeight(.medium)
          }
          .font(.system(size: scaled(11.5, factor: uiScale)).monospacedDigit())
        } else if let error {
          QuotaErrorRow(message: error)
        } else {
          QuotaPlaceholderRow(text: isLoading ? "正在查询 DeepSeek 余额…" : "在设置中保存 API Key 或开启 OpenCodex 降级后展示余额")
        }

        if let error, q != nil {
          QuotaErrorRow(message: error)
        }
      }
    }
  }
}

private struct QuotaErrorRow: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let message: String
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: scaled(11.5, factor: uiScale)))
      Text(message)
        .font(.system(size: scaled(12, factor: uiScale)))
        .lineLimit(2)
    }
    .foregroundStyle(AppTheme.amberText)
    .padding(.horizontal, 9)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppTheme.amberSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
  }
}

private struct QuotaPlaceholderRow: View {
  @Environment(\.uiScaleFactor) private var uiScale
  let text: String
  var body: some View {
    Text(text)
      .font(.system(size: scaled(12.5, factor: uiScale)))
      .foregroundStyle(AppTheme.textTertiary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 4)
  }
}

// MARK: - Compact Sticky Quota Rail (MainView Overview Left Column)

struct CompactQuotaRail: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale

  private var railWidth: CGFloat {
    d.prefs.uiScale == .comfortable ? 258 : 248
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text("常驻额度")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textSecondary)
          Spacer()
          HStack(spacing: 5) {
            let health = d.dataSourceHealthCount
            StatusLED(state: d.errors.isEmpty && health.healthy > 0 ? .ok : .warn, size: 6.5)
            if let t = d.visible.map(\.time).max() {
              Text(t, style: .time)
                .font(.system(size: scaled(11, factor: uiScale), design: .monospaced))
                .foregroundStyle(AppTheme.greenText)
            }
          }
        }
        .padding(.horizontal, 2)

        // Codex compact
        if d.prefs.sources.contains("codex") || d.codexQuota != nil {
          SurfaceCard(padding: 10.5, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 7) {
              HStack(spacing: 6) {
                ProviderLogo(brand: .codex, size: scaled(14.5, factor: uiScale))
                Text("Codex")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                if let q = d.codexQuota, let plan = extractPlanBadge(from: q.detail) {
                  BadgePill(text: plan, tone: .teal, compact: true)
                }
              }
              if let q = d.codexQuota, !q.buckets.isEmpty {
                ForEach(Array(orderedBuckets(q.buckets).prefix(2).enumerated()), id: \.offset) { _, b in
                  let val = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
                  VStack(alignment: .leading, spacing: 3) {
                    HStack {
                      Text(shortWindowLabel(b.name))
                        .font(.system(size: scaled(11.5, factor: uiScale)))
                        .foregroundStyle(AppTheme.textSecondary)
                      Spacer()
                      Text("\(val)%")
                        .font(.system(size: scaled(12, factor: uiScale), weight: .semibold).monospacedDigit())
                        .foregroundStyle(b.remaining <= d.prefs.threshold ? AppTheme.amberText : AppTheme.textPrimary)
                    }
                    QuotaProgressBar(
                      remaining: b.remaining, brand: .codex, threshold: d.prefs.threshold, height: 5,
                      timeMarkerFraction: elapsedTimeRatio(for: b, now: d.now))
                    if let burn = burnRateText(b, now: d.now) {
                      Text(burn)
                        .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
                        .foregroundStyle(AppTheme.tealText)
                        .lineLimit(1)
                    } else if b.reset != nil {
                      Text("\(countdown(b.reset, now: d.now)) 后重置")
                        .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
                        .foregroundStyle(AppTheme.textTertiary)
                    }
                  }
                }
              } else {
                Text(d.errors["codex"] ?? "等待刷新")
                  .font(.system(size: scaled(11.5, factor: uiScale)))
                  .foregroundStyle(d.errors["codex"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
              }
            }
          }
        }

        // Antigravity: Independent Cards per Account (主号 / 小号 side-by-side visibility)
        if !d.agyAccountQuotas.isEmpty {
          ForEach(Array(d.agyAccountQuotas.enumerated()), id: \.element.id) { idx, acc in
            let accName = agyAccountDisplayName(acc, index: idx)
            let tag = agySourceTag(acc)
            SurfaceCard(padding: 10.5, cornerRadius: 10) {
              VStack(alignment: .leading, spacing: 6.5) {
                HStack(spacing: 5.5) {
                  ProviderLogo(brand: .agy, size: scaled(14.5, factor: uiScale))
                  Text("反重力 · \(accName)")
                    .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                  Spacer(minLength: 4)
                  BadgePill(text: tag.text, tone: tag.tone, compact: true)
                }

                if !acc.buckets.isEmpty {
                  let split = splitAgyBuckets(acc.buckets)
                  if let g5 = split.gemini.first {
                    let g7 = split.gemini.dropFirst().first
                    railPairRow(title: "Gemini 5h / 7d", primary: g5, secondary: g7, brand: .agy)
                  }
                  if let c5 = split.claude.first {
                    let c7 = split.claude.dropFirst().first
                    railPairRow(title: "Claude 5h / 7d", primary: c5, secondary: c7, brand: .agy)
                  }
                  if split.gemini.isEmpty && split.claude.isEmpty {
                    ForEach(Array(acc.buckets.prefix(2).enumerated()), id: \.offset) { _, b in
                      railPairRow(title: b.name, primary: b, secondary: nil, brand: .agy)
                    }
                  }
                  HStack {
                    Text(acc.time, style: .time)
                      .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
                      .foregroundStyle(AppTheme.textTertiary)
                    Spacer()
                    if let firstReset = acc.buckets.compactMap(\.reset).min() {
                      Text("↻\(compactCountdown(firstReset, now: d.now))")
                        .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
                        .foregroundStyle(AppTheme.textTertiary)
                    }
                  }
                } else {
                  Text(d.errors["agy"] ?? "等待刷新")
                    .font(.system(size: scaled(11.5, factor: uiScale)))
                    .foregroundStyle(d.errors["agy"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
                }
              }
            }
          }
        } else if d.prefs.sources.contains("agy") {
          SurfaceCard(padding: 10.5, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 5.5) {
                ProviderLogo(brand: .agy, size: scaled(14.5, factor: uiScale))
                Text("反重力")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
              }
              Text(d.errors["agy"] ?? "等待刷新")
                .font(.system(size: scaled(11.5, factor: uiScale)))
                .foregroundStyle(d.errors["agy"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
            }
          }
        }

        // Gemini Web compact side-by-side
        if !d.geminiWebQuotas.isEmpty || !d.prefs.slots.isEmpty {
          let list = d.geminiWebQuotas
          SurfaceCard(padding: 10.5, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 7) {
              HStack(spacing: 6) {
                ProviderLogo(brand: .gemini, size: scaled(14.5, factor: uiScale))
                Text("Gemini 网页")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Text("Pro")
                  .font(.system(size: scaled(11, factor: uiScale), weight: .medium))
                  .foregroundStyle(AppTheme.textTertiary)
              }
              if !list.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                  ForEach(Array(list.prefix(2).enumerated()), id: \.element.id) { idx, acc in
                    if idx > 0 {
                      Rectangle().fill(AppTheme.borderSoft).frame(width: 1)
                    }
                    let sorted = orderedBuckets(acc.buckets)
                    let b5 = sorted.first
                    let b7 = sorted.dropFirst().first
                    VStack(alignment: .leading, spacing: 3) {
                      HStack {
                        Text("\(geminiAccountName(acc, index: idx))·5h")
                          .font(.system(size: scaled(11, factor: uiScale)))
                          .foregroundStyle(AppTheme.textSecondary)
                          .lineLimit(1)
                        Spacer(minLength: 2)
                        if let b5 {
                          let val5 = Int((d.prefs.used ? 100 - b5.remaining : b5.remaining).rounded())
                          Text("\(val5)%")
                            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
                        }
                      }
                      if let b5 {
                        QuotaProgressBar(
                          remaining: b5.remaining, brand: .gemini, threshold: d.prefs.threshold, height: 5,
                          timeMarkerFraction: elapsedTimeRatio(for: b5, now: d.now))
                      }
                      if let b7 {
                        let val7 = Int((d.prefs.used ? 100 - b7.remaining : b7.remaining).rounded())
                        Text("7d \(val7)%")
                          .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
                          .foregroundStyle(AppTheme.textTertiary)
                      }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                  }
                }
              } else {
                Text("等待首次刷新")
                  .font(.system(size: scaled(11.5, factor: uiScale)))
                  .foregroundStyle(AppTheme.textTertiary)
              }
            }
          }
        }

        // DeepSeek compact (always shown so top filter & left rail stay consistent)
        SurfaceCard(padding: 10, cornerRadius: 9) {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
              ProviderLogo(brand: .deepseek, size: scaled(15, factor: uiScale))
              Text("DeepSeek")
                .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
              Spacer(minLength: 4)
              if let q = d.deepSeekQuota {
                StatusLED(state: DeepSeekBalanceInfo.parse(q.detail).isAvailable ? .ok : .warn, size: 6.5)
              } else if d.errors["deepseek"] != nil {
                StatusLED(state: .warn, size: 6.5)
              } else {
                StatusLED(state: .inactive, size: 6.5)
              }
            }

            if let q = d.deepSeekQuota {
              let info = DeepSeekBalanceInfo.parse(q.detail)
              let tag = deepSeekSourceTag(q)
              HStack(alignment: .firstTextBaseline) {
                Text(info.primaryAmount)
                  .font(.system(size: scaled(17, factor: uiScale), weight: .bold, design: .monospaced))
                  .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
                Spacer()
                if let sec = info.secondaryAmounts.first {
                  Text(sec)
                    .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
                    .foregroundStyle(AppTheme.textSecondary)
                }
              }
              HStack(spacing: 6) {
                BadgePill(text: tag.text, tone: tag.tone, compact: true)
                Spacer(minLength: 2)
                Text(info.isAvailable ? "余额充足" : "余额不足")
                  .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
                  .foregroundStyle(info.isAvailable ? AppTheme.greenText : AppTheme.amberText)
              }
            } else {
              let statusText: String = {
                if let err = d.errors["deepseek"], !err.isEmpty { return err }
                if d.active.contains("deepseek") { return "正在查询余额…" }
                if d.prefs.sources.contains("deepseek") { return "等待余额刷新" }
                return d.prefs.enableThirdPartyFallback
                  ? "未配置 Key / 未连 OpenCodex"
                  : "未配置 Key（未开启降级）"
              }()
              Text(statusText)
                .font(.system(size: scaled(11.5, factor: uiScale)))
                .foregroundStyle(d.errors["deepseek"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

              HStack(spacing: 6) {
                railJumpButton("数据来源", icon: "externaldrive") {
                  d.section = .sources
                }
                railJumpButton("配置 Key", icon: "key") {
                  d.section = .settings
                }
              }
              .padding(.top, 1)
            }
          }
        }
      }
      .padding(11)
    }
    .frame(width: railWidth)
    .background(AppTheme.railBackground)
    .overlay(alignment: .trailing) {
      Rectangle().fill(AppTheme.border).frame(width: 1)
    }
  }

  private func railJumpButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: icon)
          .font(.system(size: scaled(10.5, factor: uiScale), weight: .medium))
        Text(title)
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
      }
      .foregroundStyle(AppTheme.blueText)
      .padding(.horizontal, 8)
      .padding(.vertical, 4.5)
      .background(AppTheme.blueSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(AppTheme.accent.opacity(0.28), lineWidth: 0.75)
      )
      .plainHitTarget(cornerRadius: 6, hoverFill: AppTheme.accentSoft, hoverBorder: AppTheme.accent.opacity(0.5))
    }
    .buttonStyle(.plain)
  }

  private func railPairRow(title: String, primary: Bucket, secondary: Bucket?, brand: ProviderBrand) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text(title)
          .font(.system(size: scaled(11.5, factor: uiScale)))
          .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        let p = Int((d.prefs.used ? 100 - primary.remaining : primary.remaining).rounded())
        if let secondary {
          let s = Int((d.prefs.used ? 100 - secondary.remaining : secondary.remaining).rounded())
          Text("\(p)% · \(s)%")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
        } else {
          Text("\(p)%")
            .font(.system(size: scaled(11.5, factor: uiScale), weight: .semibold).monospacedDigit())
        }
      }
      QuotaProgressBar(
        remaining: primary.remaining, brand: brand, threshold: d.prefs.threshold, height: 5,
        timeMarkerFraction: elapsedTimeRatio(for: primary, now: d.now))
    }
  }
}

// MARK: - Quota Full Page Grid (MainView .quota section)

struct QuotaOverviewGrid: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale

  private var hasAnyEnabled: Bool {
    !d.enabled.isEmpty || !d.visible.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("多供应商实时额度")
            .font(.system(size: scaled(17, factor: uiScale), weight: .bold))
            .foregroundStyle(AppTheme.textPrimary)
          Text("聚合 Codex OAuth、Antigravity CLI / Manager 快照、Gemini 网页与 DeepSeek 实时余额")
            .font(.system(size: scaled(13, factor: uiScale)))
            .foregroundStyle(AppTheme.textSecondary)
        }
        Spacer()
        Button {
          d.refresh(manual: true)
        } label: {
          Label(d.active.isEmpty ? "立即刷新全部" : "正在刷新…", systemImage: "arrow.clockwise")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
        }
        .buttonStyle(.bordered)
        .disabled(!d.active.isEmpty)
      }

      if !hasAnyEnabled {
        SurfaceCard(padding: 28) {
          ContentUnavailableView(
            "尚未启用任何额度来源",
            systemImage: "gauge.with.dots.needle.33percent",
            description: Text("前往「设置」启用 Codex、Antigravity、Gemini 网页或 DeepSeek 余额监控。")
          )
          .frame(maxWidth: .infinity)
        }
      } else {
        let columns = [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
        LazyVGrid(columns: columns, spacing: 14) {
          if d.prefs.sources.contains("codex") || d.codexQuota != nil {
            CodexQuotaCard()
          }

          if d.agyAccountQuotas.count > 1 {
            ForEach(d.agyAccountQuotas) { acc in
              AntigravityQuotaCard(fixedQuota: acc)
            }
          } else if d.prefs.sources.contains("agy") || !d.agyAccountQuotas.isEmpty {
            AntigravityQuotaCard()
          }

          if !d.geminiWebQuotas.isEmpty || !d.prefs.slots.isEmpty {
            GeminiWebQuotaCard()
          }

          if d.prefs.sources.contains("deepseek") || d.deepSeekQuota != nil {
            DeepSeekQuotaCard()
          }
        }
      }
    }
  }
}
