import Charts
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
  if lower.contains("max") { return "Max" }
  if lower.contains("pro") { return "Pro" }
  if lower.contains("plus") { return "Plus" }
  if lower.contains("team") { return "Team" }
  if lower.contains("enterprise") { return "Enterprise" }
  if lower.contains("ultra") { return "Ultra" }
  return nil
}

private func claudeAccountDisplayName(_ quota: Quota, index: Int) -> String {
  if let label = quota.accountLabel, !label.isEmpty { return label }
  if quota.id == "claude" { return "主号" }
  return "账号 \(index + 1)"
}

private func claudeSourceTag(_ quota: Quota) -> (text: String, tone: BadgeTone) {
  if let tag = quota.sourceTag, !tag.isEmpty {
    if tag == ClaudeQuota.ccsTag || tag.contains("CCS") {
      return (tag, .blue)
    }
    return (tag, .neutral)
  }
  return (ClaudeQuota.cacheTag, .neutral)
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
  var fillHeight: Bool = false

  var body: some View {
    let q = d.codexQuota
    let isLoading = d.active.contains("codex")
    let error = d.errors["codex"]

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11, fillHeight: fillHeight) {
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
                  height: compactMode ? 6 : 7,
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

// MARK: - 1.5 Claude Code Quota Card (Single & Multi-Account)

struct ClaudeQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var fixedQuota: Quota? = nil
  var fixedIndex: Int = 0
  var compactMode: Bool = false
  var fillHeight: Bool = false

  private var accounts: [Quota] {
    if let fixedQuota { return [fixedQuota] }
    return d.claudeAccountQuotas
  }

  private var selectedAccount: Quota? {
    if let fixedQuota { return fixedQuota }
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
  }

  var body: some View {
    let q = selectedAccount
    let isLoading = d.active.contains("claude")
    let error = d.errors["claude"]

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11, fillHeight: fillHeight) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 9 : 11, factor: uiScale)) {
        if fixedQuota == nil && accounts.count > 1 {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
              claudeCardHeaderLeading(quota: q)
              Spacer(minLength: 4)
              claudeCardSwitcherTrack(selected: q)
                .fixedSize(horizontal: true, vertical: false)
              claudeCardHeaderTrailing(quota: q, isLoading: isLoading)
            }
            VStack(alignment: .leading, spacing: 7) {
              HStack(spacing: 7) {
                claudeCardHeaderLeading(quota: q)
                Spacer(minLength: 4)
                claudeCardHeaderTrailing(quota: q, isLoading: isLoading)
              }
              ViewThatFits(in: .horizontal) {
                claudeCardSwitcherTrack(selected: q)
                ScrollView(.horizontal, showsIndicators: false) {
                  claudeCardSwitcherTrack(selected: q)
                }
              }
            }
          }
        } else {
          HStack(spacing: 7) {
            claudeCardHeaderLeading(quota: q)
            Spacer(minLength: 4)
            if let fixedQuota {
              BadgePill(
                text: claudeAccountDisplayName(fixedQuota, index: fixedIndex),
                tone: .neutral, compact: compactMode
              )
              .fixedSize(horizontal: true, vertical: false)
            }
            claudeCardHeaderTrailing(quota: q, isLoading: isLoading)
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
                  Text(claudeBucketDisplayLabel(b.name, verbose: true))
                    .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
                  Spacer()
                  Text("\(displayPct)% \(primarySuffix)")
                    .font(.system(size: scaled(13, factor: uiScale), weight: .semibold).monospacedDigit())
                    .foregroundStyle(isLow ? AppTheme.amberText : AppTheme.textPrimary)
                }

                QuotaProgressBar(
                  remaining: b.remaining, brand: .claude, threshold: d.prefs.threshold,
                  height: compactMode ? 6 : 7,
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
                  .foregroundStyle(AppTheme.coralText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3.5)
                  .background(AppTheme.coralSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
              }
            }
          }
        } else if let error {
          QuotaErrorRow(message: error)
        } else {
          QuotaPlaceholderRow(
            text: isLoading ? "正在读取 Claude Code 本地缓存…" : "使用 Claude Code 后自动读取本地额度缓存")
        }

        if let error, q != nil {
          QuotaErrorRow(message: error)
        }
      }
    }
  }

  @ViewBuilder
  private func claudeCardHeaderLeading(quota q: Quota?) -> some View {
    ProviderLogo(brand: .claude, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
    Text("Claude Code")
      .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
      .foregroundStyle(AppTheme.textPrimary)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
    if let q, let plan = extractPlanBadge(from: q.detail) {
      BadgePill(text: plan, tone: .coral, compact: compactMode)
        .fixedSize(horizontal: true, vertical: false)
    }
    if let q {
      let tag = claudeSourceTag(q)
      BadgePill(text: tag.text, tone: tag.tone, compact: compactMode)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  @ViewBuilder
  private func claudeCardHeaderTrailing(quota q: Quota?, isLoading: Bool) -> some View {
    if isLoading {
      ProgressView().controlSize(.mini)
    } else if let q {
      if isQuotaStale(q, d: d) {
        Image(systemName: "clock.badge.exclamationmark")
          .font(.system(size: scaled(12.5, factor: uiScale)))
          .foregroundStyle(AppTheme.amberText)
          .help("本地缓存观测时间较早，使用 Claude Code 后将自动更新")
      }
      Text(q.time, style: .time)
        .font(.system(size: scaled(11.5, factor: uiScale), design: .monospaced))
        .foregroundStyle(AppTheme.textTertiary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  private func claudeCardSwitcherTrack(selected q: Quota?) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
        let active = acc.id == q?.id
        Button {
          d.prefs.activeClaudeAccount = acc.id
        } label: {
          Text(claudeAccountDisplayName(acc, index: idx))
            .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .semibold : .medium))
            .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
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
  }
}

// MARK: - 2. Antigravity Quota Card (with Inline Account Switcher)

struct AntigravityQuotaCard: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  var fixedQuota: Quota? = nil
  var fixedIndex: Int = 0
  var compactMode: Bool = false
  var fillHeight: Bool = false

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

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11, fillHeight: fillHeight) {
      VStack(alignment: .leading, spacing: scaled(compactMode ? 9 : 11, factor: uiScale)) {
        if fixedQuota == nil && accounts.count > 1 {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
              agyCardHeaderLeading(quota: q)
              Spacer(minLength: 4)
              agyCardSwitcherTrack(selected: q)
                .fixedSize(horizontal: true, vertical: false)
              agyCardHeaderTrailing(quota: q, isLoading: isLoading)
            }
            VStack(alignment: .leading, spacing: 7) {
              HStack(spacing: 7) {
                agyCardHeaderLeading(quota: q)
                Spacer(minLength: 4)
                agyCardHeaderTrailing(quota: q, isLoading: isLoading)
              }
              ViewThatFits(in: .horizontal) {
                agyCardSwitcherTrack(selected: q)
                ScrollView(.horizontal, showsIndicators: false) {
                  agyCardSwitcherTrack(selected: q)
                }
              }
            }
          }
        } else {
          HStack(spacing: 7) {
            agyCardHeaderLeading(quota: q)
            Spacer(minLength: 4)
            if let fixedQuota {
              BadgePill(text: agyAccountDisplayName(fixedQuota, index: fixedIndex), tone: .neutral, compact: compactMode)
                .fixedSize(horizontal: true, vertical: false)
            }
            agyCardHeaderTrailing(quota: q, isLoading: isLoading)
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

  @ViewBuilder
  private func agyCardHeaderLeading(quota q: Quota?) -> some View {
    ProviderLogo(brand: .agy, size: scaled(compactMode ? 18 : 19, factor: uiScale), boxed: true)
    Text("Antigravity")
      .font(.system(size: scaled(compactMode ? 14.5 : 15, factor: uiScale), weight: .semibold))
      .foregroundStyle(AppTheme.textPrimary)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
    if let q {
      let tag = agySourceTag(q)
      BadgePill(text: tag.text, tone: tag.tone, compact: compactMode)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  @ViewBuilder
  private func agyCardHeaderTrailing(quota q: Quota?, isLoading: Bool) -> some View {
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
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  private func agyCardSwitcherTrack(selected q: Quota?) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
        let active = acc.id == q?.id
        Button {
          d.prefs.activeAgyAccount = acc.id
        } label: {
          Text(agyAccountDisplayName(acc, index: idx))
            .font(.system(size: scaled(11.5, factor: uiScale), weight: active ? .semibold : .medium))
            .foregroundStyle(active ? AppTheme.textPrimary : AppTheme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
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
        remaining: b.remaining, brand: brand, threshold: d.prefs.threshold, height: compactMode ? 6 : 7,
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
  var fillHeight: Bool = false

  var body: some View {
    let list = d.geminiWebQuotas
    let webIds = d.enabled.filter { $0.hasPrefix("web-") }
    let isLoading = webIds.contains { d.active.contains($0) }
    let firstError = webIds.compactMap { d.errors[$0] }.first
    let latestTime = list.map(\.time).max()

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11, fillHeight: fillHeight) {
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
                        remaining: b.remaining, brand: .gemini, threshold: d.prefs.threshold, height: compactMode ? 6 : 7,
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
  var fillHeight: Bool = false

  var body: some View {
    let q = d.deepSeekQuota
    let isLoading = d.active.contains("deepseek")
    let error = d.errors["deepseek"]
    let sourceTag = deepSeekSourceTag(q)

    SurfaceCard(padding: compactMode ? 12 : 14, cornerRadius: 11, fillHeight: fillHeight) {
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
        if d.isProviderVisible("codex") && (d.prefs.sources.contains("codex") || d.codexQuota != nil) {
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

        // Claude Code compact (positioned right after Codex)
        if !d.isProviderVisible("claude") {
          EmptyView()
        } else if !d.claudeAccountQuotas.isEmpty {
          let multiClaude = d.claudeAccountQuotas.count > 1
          ForEach(Array(d.claudeAccountQuotas.enumerated()), id: \.element.id) { idx, acc in
            let accName = claudeAccountDisplayName(acc, index: idx)
            let plan = extractPlanBadge(from: acc.detail)
            SurfaceCard(padding: 10.5, cornerRadius: 10) {
              VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                  ProviderLogo(brand: .claude, size: scaled(14.5, factor: uiScale))
                  Text(multiClaude ? "Claude · \(accName)" : "Claude Code")
                    .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                  Spacer(minLength: 4)
                  if let plan {
                    BadgePill(text: plan, tone: .coral, compact: true)
                  } else if let tag = acc.sourceTag, !tag.isEmpty {
                    BadgePill(text: tag, tone: .neutral, compact: true)
                  }
                }
                if !acc.buckets.isEmpty {
                  ForEach(Array(orderedBuckets(acc.buckets).prefix(4).enumerated()), id: \.offset) { _, b in
                    let val = Int((d.prefs.used ? 100 - b.remaining : b.remaining).rounded())
                    VStack(alignment: .leading, spacing: 3) {
                      HStack {
                        Text(claudeBucketDisplayLabel(b.name))
                          .font(.system(size: scaled(11.5, factor: uiScale)))
                          .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text("\(val)%")
                          .font(.system(size: scaled(12, factor: uiScale), weight: .semibold).monospacedDigit())
                          .foregroundStyle(b.remaining <= d.prefs.threshold ? AppTheme.amberText : AppTheme.textPrimary)
                      }
                      QuotaProgressBar(
                        remaining: b.remaining, brand: .claude, threshold: d.prefs.threshold, height: 5,
                        timeMarkerFraction: elapsedTimeRatio(for: b, now: d.now))
                      if let burn = burnRateText(b, now: d.now) {
                        Text(burn)
                          .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
                          .foregroundStyle(AppTheme.coralText)
                          .lineLimit(1)
                      } else if b.reset != nil {
                        Text("\(countdown(b.reset, now: d.now)) 后重置")
                          .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
                          .foregroundStyle(AppTheme.textTertiary)
                      }
                    }
                  }
                } else {
                  Text(d.errors["claude"] ?? "使用 Claude Code 后自动读取本地额度缓存")
                    .font(.system(size: scaled(11.5, factor: uiScale)))
                    .foregroundStyle(d.errors["claude"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
                }
              }
            }
          }
        } else if d.prefs.sources.contains("claude") {
          SurfaceCard(padding: 10.5, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 6) {
                ProviderLogo(brand: .claude, size: scaled(14.5, factor: uiScale))
                Text("Claude Code")
                  .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                BadgePill(text: ClaudeQuota.cacheTag, tone: .neutral, compact: true)
              }
              Text(d.errors["claude"] ?? "使用 Claude Code 后自动读取本地额度缓存")
                .font(.system(size: scaled(11.5, factor: uiScale)))
                .foregroundStyle(d.errors["claude"] != nil ? AppTheme.amberText : AppTheme.textTertiary)
            }
          }
        }

        // Antigravity: Independent Cards per Account (主号 / 小号 side-by-side visibility)
        if !d.isProviderVisible("agy") {
          EmptyView()
        } else if !d.agyAccountQuotas.isEmpty {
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
        if d.isProviderVisible("gemini") && (!d.geminiWebQuotas.isEmpty || !d.prefs.slots.isEmpty) {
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
                let rows = stride(from: 0, to: list.count, by: 2).map { start in
                  (start: start, items: Array(list[start..<min(start + 2, list.count)]))
                }
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(rows, id: \.start) { row in
                    if row.start > 0 {
                      Rectangle().fill(AppTheme.borderSoft).frame(height: 1)
                    }
                    HStack(alignment: .top, spacing: 8) {
                      ForEach(Array(row.items.enumerated()), id: \.element.id) { offset, acc in
                        let idx = row.start + offset
                        if offset > 0 {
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
                      if row.items.count == 1 && list.count > 2 {
                        Color.clear.frame(width: 1)
                        Color.clear.frame(maxWidth: .infinity)
                      }
                    }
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

        // DeepSeek compact
        if d.isProviderVisible("deepseek") {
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
          Text("聚合 Codex OAuth、Claude Code 本地缓存、Antigravity CLI / Manager 快照、Gemini 网页与 DeepSeek 实时余额")
            .font(.system(size: scaled(13, factor: uiScale)))
            .foregroundStyle(AppTheme.textSecondary)
        }
        Spacer()
        HStack(spacing: 8) {
          Button {
            d.section = .timeline
          } label: {
            Label("额度窗口", systemImage: "calendar.day.timeline.left")
              .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)

          Button {
            d.section = .forecast
          } label: {
            Label("额度预测", systemImage: "chart.line.downtrend.xyaxis")
              .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)

          Button {
            d.refresh(manual: true)
          } label: {
            Label(d.active.isEmpty ? "立即刷新全部" : "正在刷新…", systemImage: "arrow.clockwise")
              .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
          }
          .buttonStyle(.bordered)
          .disabled(!d.active.isEmpty)
        }
      }

      if !hasAnyEnabled {
        SurfaceCard(padding: 28) {
          ContentUnavailableView(
            "尚未启用任何额度来源",
            systemImage: "gauge.with.dots.needle.33percent",
            description: Text("前往「设置」开启板块展示或启用对应额度监控。")
          )
          .frame(maxWidth: .infinity)
        }
      } else {
        let cards: [(id: String, view: AnyView)] = {
          var list: [(id: String, view: AnyView)] = []
          if d.isProviderVisible("codex") && (d.prefs.sources.contains("codex") || d.codexQuota != nil) {
            list.append(("codex", AnyView(CodexQuotaCard(fillHeight: true))))
          }
          if d.isProviderVisible("claude") {
            if d.claudeAccountQuotas.count > 1 {
              for (idx, acc) in d.claudeAccountQuotas.enumerated() {
                list.append((
                  "claude-\(acc.id)",
                  AnyView(ClaudeQuotaCard(fixedQuota: acc, fixedIndex: idx, fillHeight: true)),
                ))
              }
            } else if d.prefs.sources.contains("claude") || !d.claudeAccountQuotas.isEmpty {
              list.append(("claude", AnyView(ClaudeQuotaCard(fillHeight: true))))
            }
          }
          if d.isProviderVisible("agy") {
            if d.agyAccountQuotas.count > 1 {
              for (idx, acc) in d.agyAccountQuotas.enumerated() {
                list.append((
                  "agy-\(acc.id)",
                  AnyView(AntigravityQuotaCard(fixedQuota: acc, fixedIndex: idx, fillHeight: true)),
                ))
              }
            } else if d.prefs.sources.contains("agy") || !d.agyAccountQuotas.isEmpty {
              list.append(("agy", AnyView(AntigravityQuotaCard(fillHeight: true))))
            }
          }
          if d.isProviderVisible("gemini") && (!d.geminiWebQuotas.isEmpty || !d.prefs.slots.isEmpty) {
            list.append(("gemini", AnyView(GeminiWebQuotaCard(fillHeight: true))))
          }
          if d.isProviderVisible("deepseek") && (d.prefs.sources.contains("deepseek") || d.deepSeekQuota != nil) {
            list.append(("deepseek", AnyView(DeepSeekQuotaCard(fillHeight: true))))
          }
          return list
        }()

        let rows = stride(from: 0, to: cards.count, by: 2).map { start in
          (start: start, items: Array(cards[start..<min(start + 2, cards.count)]))
        }
        VStack(spacing: 14) {
          ForEach(rows, id: \.start) { row in
            HStack(alignment: .top, spacing: 14) {
              ForEach(row.items, id: \.id) { item in
                item.view
                  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
              }
              if row.items.count == 1 {
                Color.clear
                  .frame(maxWidth: .infinity)
              }
            }
            .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
  }
}

// MARK: - Dedicated Quota Forecast Tab Workspace (MainView .forecast section)

struct QuotaForecastWorkspace: View {
  @Environment(Dashboard.self) var d
  @Environment(\.uiScaleFactor) private var uiScale
  @State private var selectedQuotaID = ""
  @State private var selectedBucketName = ""
  @State private var contentWidth: CGFloat = 0

  private var forecastQuotas: [Quota] {
    d.visible.filter { !$0.buckets.isEmpty && $0.id != "deepseek" }
  }

  private var forecastColumnCount: Int {
    let count = activeForecasts.count
    guard count > 1 else { return 1 }
    if contentWidth > 0 && contentWidth < scaled(560, factor: uiScale) {
      return 1
    }
    switch count {
    case 2, 4:
      return 2
    case 3:
      return (contentWidth == 0 || contentWidth >= scaled(840, factor: uiScale)) ? 3 : 2
    default:
      if contentWidth > 0 {
        return min(count, max(1, Int((contentWidth + 12) / (scaled(280, factor: uiScale) + 12))))
      }
      return min(count, 3)
    }
  }

  private var activeQuota: Quota? {
    if let hit = forecastQuotas.first(where: { $0.id == selectedQuotaID }) {
      return hit
    }
    return forecastQuotas.first
  }

  private var activeForecasts: [QuotaBucketForecast] {
    guard let q = activeQuota else { return [] }
    if let cached = d.quotaForecasts[q.id],
      cached.count == q.buckets.count,
      cached.first?.observedAt == q.time,
      cached.first?.accountId == q.accountId,
      zip(cached, q.buckets).allSatisfy({
        $0.bucketName == $1.name && abs($0.currentRemaining - $1.remaining) < 0.01
      })
    {
      return cached
    }
    let prov = QuotaForecastEngine.canonicalProvider(for: q)
    let own = d.activityProfiles[prov]
    let profile = (own?.activeDays ?? 0) >= 3 ? own : d.activityProfiles["_all"]
    let sourceLabel = (own?.activeDays ?? 0) >= 3 ? prov : "全局"
    return q.buckets.map { b in
      QuotaForecastEngine.analyze(
        quota: q, bucket: b, history: [], profile: profile,
        profileSourceLabel: sourceLabel, now: d.now)
    }
  }

  private var activeChartForecast: QuotaBucketForecast? {
    if let hit = activeForecasts.first(where: { $0.bucketName == selectedBucketName }) {
      return hit
    }
    return activeForecasts.first(where: { $0.windowKind == .weekly7d }) ?? activeForecasts.first
  }

  private var forecastTabLabels: [String: String] {
    let claudeTotal = forecastQuotas.filter { $0.id == "claude" || $0.id.hasPrefix("claude-") }.count
    var claudeIdx = 0
    var agyIdx = 0
    var geminiIdx = 0
    var rawLabels: [(id: String, base: String, tag: String?)] = []
    var counts = [String: Int]()
    for q in forecastQuotas {
      let base: String
      if q.id == "codex" {
        base = "Codex"
      } else if q.id == "claude" || q.id.hasPrefix("claude-") {
        base = claudeTotal > 1
          ? "Claude · \(claudeAccountDisplayName(q, index: claudeIdx))"
          : "Claude Code"
        claudeIdx += 1
      } else if q.id == "agy" || q.id.hasPrefix("agy-") || q.id.hasPrefix("manager-") {
        base = "反重力 · \(agyAccountDisplayName(q, index: agyIdx))"
        agyIdx += 1
      } else if q.id.hasPrefix("web-") || q.id.hasPrefix("cache-") {
        base = "Gemini · \(geminiAccountName(q, index: geminiIdx))"
        geminiIdx += 1
      } else {
        base = q.title
      }
      counts[base, default: 0] += 1
      rawLabels.append((id: q.id, base: base, tag: q.sourceTag))
    }
    var result = [String: String]()
    var seen = [String: Int]()
    for item in rawLabels {
      if (counts[item.base] ?? 0) > 1 {
        let ordinal = seen[item.base, default: 0] + 1
        seen[item.base] = ordinal
        if let tag = item.tag, !tag.isEmpty {
          let candidate = "\(item.base) (\(tag))"
          result[item.id] = result.values.contains(candidate) ? "\(item.base) #\(ordinal)" : candidate
        } else {
          result[item.id] = "\(item.base) #\(ordinal)"
        }
      } else {
        result[item.id] = item.base
      }
    }
    return result
  }

  private func quotaTabLabel(_ q: Quota, index: Int) -> String {
    if let resolved = forecastTabLabels[q.id] { return resolved }
    if q.id == "codex" { return "Codex" }
    if q.id == "claude" || q.id.hasPrefix("claude-") {
      let multi = forecastQuotas.filter { $0.id == "claude" || $0.id.hasPrefix("claude-") }.count > 1
      return multi ? "Claude · \(claudeAccountDisplayName(q, index: index))" : "Claude Code"
    }
    if q.id == "agy" || q.id.hasPrefix("agy-") || q.id.hasPrefix("manager-") {
      return "反重力 · \(agyAccountDisplayName(q, index: index))"
    }
    if q.id.hasPrefix("web-") || q.id.hasPrefix("cache-") {
      return "Gemini · \(geminiAccountName(q, index: index))"
    }
    return q.title
  }

  private func forecastBucketTitle(_ rawName: String) -> String {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    if lower == "5h" || lower == "5 小时" || lower == "5小时" { return "5h 窗口" }
    if lower == "7d" || lower == "每周" || lower == "weekly" || lower == "7天" { return "周额度 7d" }
    return trimmed
  }

  private func statusTone(_ status: ForecastStatus) -> BadgeTone {
    switch status {
    case .comfortable: .green
    case .steadyNoReset: .blue
    case .tight, .stalePendingRefresh: .amber
    case .willExhaustBeforeReset, .exhausted: .red
    case .insufficientData: .neutral
    }
  }

  private func formatForecastTime(_ date: Date, kind: QuotaWindowKind) -> String {
    let cal = Calendar.current
    let hm = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    if cal.isDateInToday(date) {
      return "今天 " + hm
    }
    if cal.isDateInTomorrow(date) {
      return "明天 " + hm
    }
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M/d EEE HH:mm"
    return f.string(from: date)
  }

  private func compactSpan(_ seconds: TimeInterval) -> String {
    let totalMin = max(1, Int((seconds / 60.0).rounded()))
    if totalMin < 60 { return "\(totalMin) 分钟" }
    let hours = totalMin / 60
    let mins = totalMin % 60
    if hours < 24 {
      return mins > 0 ? "\(hours)h \(mins)m" : "\(hours) 小时"
    }
    let days = hours / 24
    let remH = hours % 24
    return remH > 0 ? "\(days) 天 \(remH) 小时" : "\(days) 天"
  }

  private func primaryHeadline(for f: QuotaBucketForecast) -> (title: String, detail: String, color: Color) {
    switch f.status {
    case .exhausted:
      let resetNote = f.reset.map { "距重置还有 \(countdown($0, now: d.now))" } ?? "等待官方重置"
      return ("已耗尽", resetNote, AppTheme.redText)
    case .willExhaustBeforeReset:
      if let dep = f.predictedDepletion {
        let lead = f.reset.map { "早于重置 \(compactSpan(max(0, $0.timeIntervalSince(dep))))" } ?? "将提前触顶"
        return ("预计 \(formatForecastTime(dep, kind: f.windowKind)) 用完", lead, AppTheme.redText)
      }
      return ("预计重置前耗尽", "消耗速度高于安全配速", AppTheme.redText)
    case .tight:
      if let rem = f.projectedRemainingAtReset {
        return ("预计勉强撑到重置", "重置时预计仅余 \(Int(rem.rounded()))%", AppTheme.amberText)
      }
      if let dep = f.predictedDepletion {
        return ("预计 \(formatForecastTime(dep, kind: f.windowKind)) 用完", "官方未返回重置时间 · 余量偏紧", AppTheme.amberText)
      }
      return ("余量偏紧", "建议适当控制单次大上下文", AppTheme.amberText)
    case .comfortable:
      if let rem = f.projectedRemainingAtReset {
        return ("预计可撑到重置", "重置时预计仍余 \(Int(rem.rounded()))%", AppTheme.greenText)
      }
      return ("消耗节奏宽裕", "当前剩余充足", AppTheme.greenText)
    case .steadyNoReset:
      if let dep = f.predictedDepletion {
        return ("预计 \(formatForecastTime(dep, kind: f.windowKind)) 用完", "官方未返回重置时间 · 仅按当前速率推演", AppTheme.blueText)
      }
      return ("按当前速率运行", "官方未返回重置时间", AppTheme.blueText)
    case .stalePendingRefresh:
      return ("重置周期已过", "请点击右上角立即刷新获取新周期额度", AppTheme.amberText)
    case .insufficientData:
      if f.windowKind == .other {
        return ("仅展示历史趋势", "非 5h/7d 标准窗口暂不输出预测", AppTheme.textSecondary)
      }
      if f.windowKind == .weekly7d, let safe = f.safeBudgetPerDay {
        return ("当前几乎未消耗", String(format: "每日安全预算 %.1f%%/天", safe), AppTheme.textSecondary)
      }
      return ("等待更多消耗样本", "继续正常使用后自动生成预测曲线", AppTheme.textSecondary)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .center, spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text("额度消耗分析与用完预测")
            .font(.system(size: scaled(17, factor: uiScale), weight: .bold))
            .foregroundStyle(AppTheme.textPrimary)
          Text("5h 窗口采用指数加权活跃速率，7d 周额度结合近 30 天个人作息权重与安全配速推演")
            .font(.system(size: scaled(13, factor: uiScale)))
            .foregroundStyle(AppTheme.textSecondary)
        }
        Spacer()
        Button {
          d.refresh(manual: true)
        } label: {
          Label(d.active.isEmpty ? "立即刷新额度" : "正在刷新…", systemImage: "arrow.clockwise")
            .font(.system(size: scaled(12.5, factor: uiScale), weight: .medium))
        }
        .buttonStyle(.bordered)
        .disabled(!d.active.isEmpty)
      }

      if forecastQuotas.isEmpty {
        SurfaceCard(padding: 28) {
          ContentUnavailableView(
            "暂无可预测的额度窗口",
            systemImage: "chart.line.downtrend.xyaxis",
            description: Text("请先在「数据来源」启用 Codex、Claude Code、Antigravity 或 Gemini 网页额度并刷新。")
          )
          .frame(maxWidth: .infinity)
        }
      } else {
        SurfaceCard(padding: 15, cornerRadius: 12) {
          VStack(alignment: .leading, spacing: 14) {
            // Provider / Account Selector
            HStack(alignment: .center, spacing: 10) {
              Text("选择账号与额度源")
                .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
              Spacer(minLength: 8)
              providerSelectorPills
            }

            // Forecast Summary Cards per Bucket (Equal-width grid aligned flush with chart & rhythm boxes)
            let cols = Array(
              repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
              count: forecastColumnCount)
            LazyVGrid(columns: cols, spacing: 12) {
              ForEach(activeForecasts) { f in
                forecastSummaryCard(f)
              }
            }

            // Burn Trajectory Chart
            if let chartForecast = activeChartForecast {
              forecastChartBox(chartForecast)
            }

            // Learned Personal 24-Hour Activity Rhythm
            if let q = activeQuota {
              let prov = QuotaForecastEngine.canonicalProvider(for: q)
              let own = d.activityProfiles[prov]
              let resolved = (own?.activeDays ?? 0) >= 3 ? own : d.activityProfiles["_all"]
              let resolvedLabel = (own?.activeDays ?? 0) >= 3 ? prov : "全局"
              if let profile = resolved, profile.activeDays >= 3 {
                activityRhythmStrip(profile: profile, providerLabel: resolvedLabel)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
          } action: { newWidth in
            if abs(newWidth - contentWidth) > 1 {
              contentWidth = newWidth
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      await d.refreshForecasts()
    }
  }

  private var providerSelectorTrack: some View {
    let labels = forecastTabLabels
    return HStack(spacing: 2.5) {
      ForEach(Array(forecastQuotas.enumerated()), id: \.element.id) { idx, q in
        let isSelected = q.id == activeQuota?.id
        Button {
          selectedQuotaID = q.id
          selectedBucketName = ""
        } label: {
          Text(labels[q.id] ?? quotaTabLabel(q, index: idx))
            .font(.system(size: scaled(11.5, factor: uiScale), weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? AppTheme.textPrimary : AppTheme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
              isSelected ? AppTheme.segmentActive : Color.clear,
              in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .plainHitTarget(cornerRadius: 6, showHoverEffect: !isSelected)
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
  }

  private var providerSelectorPills: some View {
    ViewThatFits(in: .horizontal) {
      providerSelectorTrack
      ScrollView(.horizontal, showsIndicators: false) {
        providerSelectorTrack
      }
    }
  }

  private func forecastMetricItems(_ f: QuotaBucketForecast) -> [(label: String, value: String, color: Color)] {
    var items = [(label: String, value: String, color: Color)]()
    if f.windowKind == .short5h {
      if let rate = f.burnRatePerHour {
        items.append(("活跃速率", String(format: "%.1f%%/h", rate), AppTheme.blueText))
      }
      if let safe = f.safeBudgetPerHour {
        items.append(("安全配速", String(format: "%.1f%%/h", safe), AppTheme.tealText))
      }
    } else if f.windowKind == .weekly7d {
      if let rate = f.burnRatePerDay {
        items.append(("近期日耗", String(format: "%.1f%%/天", rate), AppTheme.blueText))
      }
      if let safe = f.safeBudgetPerDay {
        items.append(("安全预算", String(format: "%.1f%%/天", safe), AppTheme.tealText))
      }
    }
    if let tpp = f.weightedTokensPerPercent {
      items.append(("1% ≈", "\(compact(Int(tpp))) 加权 tok", AppTheme.purpleText))
    }
    return items
  }

  private func forecastSummaryCard(_ f: QuotaBucketForecast) -> some View {
    let headline = primaryHeadline(for: f)
    let isSelectedForChart = activeChartForecast?.bucketName == f.bucketName
    let metrics = forecastMetricItems(f)
    return Button {
      selectedBucketName = f.bucketName
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Text(forecastBucketTitle(f.bucketName))
            .font(.system(size: scaled(13, factor: uiScale), weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
          BadgePill(text: f.status.label, tone: statusTone(f.status), compact: true)
          Spacer(minLength: 4)
          BadgePill(text: f.confidence.label, tone: .neutral, compact: true)
        }

        VStack(alignment: .leading, spacing: 2.5) {
          Text(headline.title)
            .font(.system(size: scaled(15, factor: uiScale), weight: .bold).monospacedDigit())
            .foregroundStyle(headline.color)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
          Text(headline.detail)
            .font(.system(size: scaled(12, factor: uiScale)).monospacedDigit())
            .foregroundStyle(AppTheme.textSecondary)
            .lineLimit(1)
        }

        if !metrics.isEmpty {
          WrappingHStack(spacing: 6, rowSpacing: 5) {
            ForEach(Array(metrics.enumerated()), id: \.offset) { _, item in
              metricChip(item.label, value: item.value, color: item.color)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        Spacer(minLength: 0)

        Text(forecastBasisText(f))
          .font(.system(size: scaled(11, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, minHeight: scaled(114, factor: uiScale), alignment: .topLeading)
      .padding(11)
      .background(
        AppTheme.surfaceSecondary.opacity(isSelectedForChart ? 0.85 : 0.45),
        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(
            isSelectedForChart ? AppTheme.teal.opacity(0.65) : AppTheme.borderSoft,
            lineWidth: isSelectedForChart ? 1.2 : 0.75)
      )
      .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func forecastBasisText(_ f: QuotaBucketForecast) -> String {
    if f.status == .stalePendingRefresh {
      return "快照时间早于当前重置周期，刷新后更新预测"
    }
    if f.windowKind == .weekly7d && f.usedPersonalSchedule {
      let src = f.profileSourceLabel ?? "本地"
      return "结合近 \(f.activeDays) 个活跃天（\(src)）个人作息 · \(f.sampleCount) 个周期采样"
    }
    if f.sampleCount >= 2 {
      return "基于当前周期 \(f.sampleCount) 个刷新采样推演"
    }
    return "基于当前剩余与重置倒计时估算（持续刷新后将更精准）"
  }

  private func metricChip(_ label: String, value: String, color: Color) -> some View {
    HStack(spacing: 4) {
      Text(label)
        .foregroundStyle(AppTheme.textTertiary)
      Text(value)
        .foregroundStyle(color)
        .fontWeight(.semibold)
    }
    .font(.system(size: scaled(11, factor: uiScale)).monospacedDigit())
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        .strokeBorder(AppTheme.borderSoft, lineWidth: 0.6)
    )
  }

  private func forecastChartBox(_ f: QuotaBucketForecast) -> some View {
    let histPoints = f.points.filter { !$0.isProjected }
    let projPoints = f.points.filter { $0.isProjected }

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("\(forecastBucketTitle(f.bucketName)) 剩余趋势与预测曲线")
          .font(.system(size: scaled(12.5, factor: uiScale), weight: .semibold))
          .foregroundStyle(AppTheme.textPrimary)
        Spacer()
        HStack(spacing: 10) {
          legendItem(color: AppTheme.accent, dashed: false, label: "历史剩余")
          legendItem(color: AppTheme.teal, dashed: true, label: "推演预测")
          if f.reset != nil {
            legendItem(color: AppTheme.amber, dashed: true, label: "官方重置")
          }
        }
      }

      if histPoints.count + projPoints.count < 2 {
        Text("采样点积累中（至少需要 2 个观测点或有效消耗后绘制曲线）")
          .font(.system(size: scaled(12, factor: uiScale)))
          .foregroundStyle(AppTheme.textTertiary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 24)
      } else {
        Chart {
          ForEach(histPoints) { pt in
            AreaMark(
              x: .value("时间", pt.time),
              y: .value("剩余%", pt.remaining)
            )
            .foregroundStyle(
              LinearGradient(
                colors: [AppTheme.accent.opacity(0.22), AppTheme.accent.opacity(0.02)],
                startPoint: .top, endPoint: .bottom)
            )
            LineMark(
              x: .value("时间", pt.time),
              y: .value("剩余%", pt.remaining),
              series: .value("序列", "历史")
            )
            .foregroundStyle(AppTheme.accent)
            .lineStyle(StrokeStyle(lineWidth: 2))
          }

          ForEach(projPoints) { pt in
            LineMark(
              x: .value("时间", pt.time),
              y: .value("剩余%", pt.remaining),
              series: .value("序列", "预测")
            )
            .foregroundStyle(
              f.status == .willExhaustBeforeReset ? AppTheme.red : AppTheme.teal
            )
            .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
          }

          RuleMark(y: .value("低额度警戒", d.prefs.threshold))
            .foregroundStyle(AppTheme.amber.opacity(0.45))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

          if let reset = f.reset {
            RuleMark(x: .value("重置", reset))
              .foregroundStyle(AppTheme.amber)
              .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
              .annotation(position: .top, alignment: .trailing) {
                Text("重置")
                  .font(.system(size: scaled(10, factor: uiScale), weight: .semibold))
                  .foregroundStyle(AppTheme.amberText)
                  .padding(.horizontal, 5)
                  .padding(.vertical, 1.5)
                  .background(AppTheme.amberSoft, in: Capsule())
              }
          }
        }
        .chartYScale(domain: 0...100)
        .chartYAxis {
          AxisMarks(values: [0, 25, 50, 75, 100]) { val in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
              .foregroundStyle(AppTheme.borderSoft)
            AxisValueLabel {
              if let v = val.as(Int.self) {
                Text("\(v)%")
                  .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
                  .foregroundStyle(AppTheme.textTertiary)
              }
            }
          }
        }
        .chartXAxis {
          AxisMarks(values: .automatic(desiredCount: 5)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
              .foregroundStyle(AppTheme.borderSoft.opacity(0.6))
            AxisValueLabel()
              .font(.system(size: scaled(10.5, factor: uiScale), design: .monospaced))
              .foregroundStyle(AppTheme.textTertiary)
          }
        }
        .frame(height: scaled(172, factor: uiScale))
      }
    }
    .padding(11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppTheme.surfaceSecondary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
    )
  }

  private func legendItem(color: Color, dashed: Bool, label: String) -> some View {
    HStack(spacing: 4) {
      if dashed {
        Rectangle()
          .stroke(color, style: StrokeStyle(lineWidth: 1.8, dash: [3, 2]))
          .frame(width: 14, height: 1.5)
      } else {
        Capsule()
          .fill(color)
          .frame(width: 14, height: 2.5)
      }
      Text(label)
        .font(.system(size: scaled(10.5, factor: uiScale)))
        .foregroundStyle(AppTheme.textTertiary)
    }
  }

  private func activityRhythmStrip(profile: UsageActivityProfile, providerLabel: String) -> some View {
    let peak = max(0.01, profile.hourlyWeights.max() ?? 0.04)
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("个人 24 小时活跃权重（\(providerLabel) · 近 30 天 \(profile.activeDays) 个活跃天）")
          .font(.system(size: scaled(11.5, factor: uiScale), weight: .medium))
          .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text(
          String(
            format: "工作日 %.2fx · 周末 %.2fx",
            profile.weekdayFactor, profile.weekendFactor)
        )
        .font(.system(size: scaled(11, factor: uiScale), design: .monospaced))
        .foregroundStyle(AppTheme.textTertiary)
      }

      HStack(alignment: .bottom, spacing: 3) {
        ForEach(0..<24, id: \.self) { hour in
          let ratio = min(1.0, max(0.08, profile.hourlyWeights[hour] / peak))
          VStack(spacing: 2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(ratio > 0.65 ? AppTheme.teal : AppTheme.accent.opacity(0.35 + ratio * 0.45))
              .frame(height: max(3, CGFloat(ratio) * 24))
            if hour % 4 == 0 {
              Text("\(hour)")
                .font(.system(size: scaled(9.5, factor: uiScale), design: .monospaced))
                .foregroundStyle(AppTheme.textTertiary)
            } else {
              Text(" ")
                .font(.system(size: scaled(9.5, factor: uiScale)))
            }
          }
          .frame(maxWidth: .infinity)
          .help(String(format: "%02d:00 活跃占比 %.1f%%", hour, profile.hourlyWeights[hour] * 100))
        }
      }
      .frame(height: 38)
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppTheme.surfaceSecondary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(AppTheme.borderSoft, lineWidth: 0.75)
    )
  }
}
