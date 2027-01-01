import Foundation
import XCTest
import UsageCore

final class QuotaWindowTimelineTests: XCTestCase {
  private var calendar: Calendar {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    value.firstWeekday = 2
    return value
  }

  private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2025, month: 3, day: day, hour: hour, minute: minute))!
  }

  func testWeeklyUsesSundayAndLocalMidnightsAcrossDaylightSavingAndSpans() {
    func page(_ offset: Int, span: QuotaWindowSpan? = nil) -> QuotaWindowTimeline {
      QuotaWindowTimelineBuilder.build(
        quotas: [], scale: .weekly, span: span, pageOffset: offset,
        now: date(9, 16), calendar: calendar)
    }
    let current = page(0)
    XCTAssertEqual(current.span, .twoWeeks)
    XCTAssertEqual(current.axisStart, date(9))
    XCTAssertEqual(current.axisEnd, date(23))
    XCTAssertEqual(current.tickDates, (9...22).map { date($0) })
    XCTAssertEqual(page(-1).axisStart, date(2))
    XCTAssertEqual(page(1).axisStart, date(16))
    XCTAssertEqual(page(1).axisEnd, date(30))
    XCTAssertLessThan(current.fraction(for: date(8)), 0)
    XCTAssertGreaterThan(current.fraction(for: date(24)), 1)

    let oneW = page(0, span: .oneWeek)
    XCTAssertEqual(oneW.span, .oneWeek)
    XCTAssertEqual(oneW.tickDates.count, 7)
    XCTAssertEqual(oneW.axisEnd, date(16))

    let fourW = page(0, span: .fourWeeks)
    XCTAssertEqual(fourW.span, .fourWeeks)
    XCTAssertEqual(fourW.tickDates.count, 28)
    XCTAssertEqual(fourW.axisEnd, calendar.date(byAdding: .day, value: 28, to: date(9))!)
  }

  func testFiveHourDefaultsToThreeDaysAndSupportsZoomSpans() {
    let now = date(12, 10, 59)
    let threeDay = QuotaWindowTimelineBuilder.build(
      quotas: [], scale: .fiveHour, now: now, calendar: calendar)
    XCTAssertEqual(threeDay.span, .threeDays)
    XCTAssertEqual(threeDay.axisStart, date(12, 0))
    XCTAssertEqual(threeDay.axisEnd, date(15, 0))
    XCTAssertEqual(threeDay.tickDates.count, 12)
    XCTAssertEqual(threeDay.tickDates[0], date(12, 0))
    XCTAssertEqual(threeDay.tickDates[1], date(12, 6))
    XCTAssertEqual(threeDay.tickDates[4], date(13, 0))
    XCTAssertEqual(threeDay.tickDates[8], date(14, 0))

    let nextDay = QuotaWindowTimelineBuilder.build(
      quotas: [], scale: .fiveHour, span: .threeDays, pageOffset: 1, now: now, calendar: calendar)
    XCTAssertEqual(nextDay.axisStart, date(13, 0))
    XCTAssertEqual(nextDay.axisEnd, date(16, 0))

    let oneDay = QuotaWindowTimelineBuilder.build(
      quotas: [], scale: .fiveHour, span: .oneDay, now: now, calendar: calendar)
    XCTAssertEqual(oneDay.axisStart, date(12, 0))
    XCTAssertEqual(oneDay.axisEnd, date(13, 0))
    XCTAssertEqual(oneDay.tickDates.count, 8)

    func hourly(_ offset: Int) -> QuotaWindowTimeline {
      QuotaWindowTimelineBuilder.build(
        quotas: [], scale: .fiveHour, span: .twelveHours, pageOffset: offset, now: now,
        calendar: calendar)
    }
    var h12 = hourly(0)
    XCTAssertEqual(h12.span, .twelveHours)
    XCTAssertEqual(h12.axisStart, date(12, 7))
    XCTAssertEqual(h12.axisEnd, date(12, 19))
    XCTAssertEqual(h12.tickDates, (7...19).map { date(12, $0) })
    XCTAssertEqual(h12.fraction(for: date(12, 13)), 0.5)
    XCTAssertEqual(hourly(-1).axisStart, date(12, 1))
    XCTAssertEqual(hourly(1).axisStart, date(12, 13))
    h12.axisEnd = h12.axisStart
    XCTAssertEqual(h12.fraction(for: date(12, 13)), 0)
  }

  func testCycleSegmentsGeneratePastCurrentAndRepeatingFutureCycles() {
    let now = date(12, 8, 0)
    let q = Quota("claude", "", "Pro", [Bucket("5h", 85, date(12, 10, 0))])
    let timeline = QuotaWindowTimelineBuilder.build(
      quotas: [q], scale: .fiveHour, span: .threeDays, now: now, calendar: calendar)
    let row = try! XCTUnwrap(timeline.rows.first)
    let segs = row.cycleSegments(in: timeline.axisStart, to: timeline.axisEnd)
    XCTAssertEqual(segs.filter { $0.kind == .past }.count, 1)
    XCTAssertEqual(segs.filter { $0.kind == .current }.count, 1)
    XCTAssertGreaterThanOrEqual(segs.filter { $0.kind == .future }.count, 12)
    XCTAssertEqual(segs.first(where: { $0.kind == .current })?.start, date(12, 5, 0))
    XCTAssertEqual(segs.first(where: { $0.kind == .current })?.end, date(12, 10, 0))
    XCTAssertEqual(segs.first(where: { $0.kind == .past })?.end, date(12, 5, 0))
    XCTAssertEqual(segs.first(where: { $0.kind == .future })?.start, date(12, 10, 0))
    XCTAssertEqual(segs.first(where: { $0.kind == .future })?.end, date(12, 15, 0))
  }

  func testRowVisibilityFilteringUpdatesRowsAndRecommendation() {
    let now = date(12, 8, 0)
    let quotas = [
      Quota("agy-main", "", "", [
        Bucket("Gemini · 7d", 60, date(16, 0)),
        Bucket("Claude · 7d", 90, date(13, 0)),
      ], accountLabel: "A1"),
      Quota("codex", "", "Plus", [Bucket("7d", 40, date(15, 0))]),
    ]
    let full = QuotaWindowTimelineBuilder.build(quotas: quotas, scale: .weekly, now: now)
    XCTAssertEqual(full.allRows.count, 3)
    XCTAssertEqual(full.rows.count, 3)
    XCTAssertEqual(full.recommendation?.rowId, "agy-main|claude")

    let hideClaudePool = QuotaWindowTimelineBuilder.build(
      quotas: quotas, scale: .weekly, hideAgyClaudePool: true, now: now)
    XCTAssertEqual(hideClaudePool.allRows.count, 3)
    XCTAssertEqual(hideClaudePool.rows.map(\.id), ["agy-main|gemini", "codex"])
    XCTAssertEqual(hideClaudePool.recommendation?.rowId, "agy-main|gemini")

    let hideManual = QuotaWindowTimelineBuilder.build(
      quotas: quotas, scale: .weekly, hiddenRowIds: ["agy-main|claude", "codex"], now: now)
    XCTAssertEqual(hideManual.rows.map(\.id), ["agy-main|gemini"])
    XCTAssertNil(hideManual.recommendation)
  }

  func testPoolsStaySeparateAndInAccountOrder() {
    let quotas = [
      Quota("manager-alt", "", "备用 · Manager 快照", [
        Bucket("GPT · 每周", 30), Bucket("Gemini · 7d", 80),
        Bucket("Gemini · 5 小时", 60), Bucket("third 5h", 40),
      ]),
      Quota("agy", "", "", [Bucket("Claude · 每周", 50)]),
      Quota("agy-alt", "", "", [Bucket("7d", 10)], accountLabel: "测试"),
    ]
    let rows = QuotaWindowTimelineBuilder.build(quotas: quotas, scale: .weekly).rows
    XCTAssertEqual(rows.map(\.id), ["manager-alt|gemini", "manager-alt|claude", "agy", "agy-alt"])
    XCTAssertEqual(rows.map(\.remaining), [80, 30, 50, 10])
    XCTAssertEqual(rows.map(\.title), ["备用", "备用", "主号", "测试"].map { "Antigravity · " + $0 })
    XCTAssertEqual(rows.compactMap(\.subtitle), ["Gemini 模型", "Claude / GPT"])
    XCTAssertEqual(rows.map { $0.companionBadges.map(\.remaining) }, [[60, 80], [40, 30], [50], [10]])
  }

  func testProvidersPlansPrimaryAndForecast() {
    let now = date(12)
    let quotas = [
      Quota("codex", "", "ChatGPT · Plus", [Bucket("7d", 40)]),
      Quota("claude-a", "", "测试 · Max 5x", [
        Bucket("Opus 7d", 10), Bucket("5h", 20, date(12, 4)),
        Bucket("7d", 30, date(15), burnRatePerHour: 3, estimatedDepletion: date(13)),
        Bucket("Sonnet weekly", 50),
      ], time: now, sourceTag: "缓存", accountLabel: "测试", isStale: true),
      Quota("web-1", "", "账号槽位 1 · Pro", [Bucket("5h", 70)]),
      Quota("cache-alt", "", "备用 · Web 快照", [Bucket("7d", 80)]),
    ]
    let rows = QuotaWindowTimelineBuilder.build(quotas: quotas, scale: .weekly, now: now).rows
    XCTAssertEqual(rows.map(\.providerKey), ["codex", "claude", "gemini", "gemini"])
    XCTAssertEqual(rows.map(\.title), ["Codex", "Claude Code", "Gemini · 小号", "Gemini · 备用"])
    XCTAssertEqual(rows.map(\.subtitle), ["Plus", "Max 5x", "Pro", nil])
    let row = rows[1]
    XCTAssertEqual(row.companionBadges.map(\.label), ["5h", "Opus 7d", "7d", "Sonnet 7d"])
    XCTAssertEqual(row.companionBadges.filter(\.isPrimary).map(\.remaining), [30])
    XCTAssertEqual(row.burnRatePerHour, 3)
    XCTAssertEqual(row.estimatedDepletion, date(13))
    XCTAssertEqual(row.observedAt, now)
    XCTAssertEqual(row.sourceTag, "缓存")
    XCTAssertTrue(row.isStale)
    XCTAssertEqual(row.windowStart, date(15).addingTimeInterval(-7 * 86400))
    XCTAssertEqual(row.nextResetAt, date(22))
    XCTAssertEqual(row.secondNextResetAt, date(29))
    let short = QuotaWindowTimelineBuilder.build(
      quotas: quotas + [Quota("claude", "", "Pro", [Bucket("7d", 90)])],
      scale: .fiveHour, now: now).rows
    XCTAssertEqual(short.map(\.remaining), [40, 20, 70, 80, 90])
    XCTAssertEqual(short[1].title, "Claude · 测试")
    XCTAssertEqual(short.last?.title, "Claude · 主号")
    XCTAssertEqual(short[1].windowStart, date(11, 23))
    XCTAssertEqual(short[1].nextResetAt, date(12, 9))
  }

  func testStatesClampingAndFiltering() {
    let now = date(12)
    let quotas = [
      Quota("deepseek", "", "", [Bucket("7d", 50)]), Quota("empty", "", "", []),
      Quota("full", "", "", [Bucket("7d", 99.5)]),
      Quota("missing", "", "", [Bucket("7d", 99.49)]),
      Quota("expired", "", "", [Bucket("7d", -1, now)]),
      Quota("active", "", "", [Bucket("7d", 101, date(13))]),
    ]
    let timeline = QuotaWindowTimelineBuilder.build(quotas: quotas, scale: .weekly, now: now)
    XCTAssertEqual(timeline.rows.map(\.state), [.idleFull, .unknownReset, .expiredPendingRefresh, .active])
    XCTAssertEqual(timeline.rows.map(\.remaining), [99.5, 99.49, 0, 100])
    for row in timeline.rows.prefix(2) {
      XCTAssertNil(row.windowStart)
      XCTAssertNil(row.resetAt)
      XCTAssertNil(row.nextResetAt)
      XCTAssertNil(row.secondNextResetAt)
    }
    XCTAssertNil(timeline.recommendation)
  }

  func testRecommendationFiltersThenRanksByScoreTimeAndID() {
    let now = date(12)
    func quota(_ id: String, _ remaining: Double, _ hours: Double) -> Quota {
      Quota(id, "", "", [Bucket("5h", remaining, now.addingTimeInterval(hours * 3600))])
    }
    func winner(_ quotas: [Quota]) -> String? {
      QuotaWindowTimelineBuilder.build(quotas: quotas, scale: .fiveHour, now: now).recommendation?.rowId
    }
    let soon = quota("z", 20, 0.5)
    XCTAssertNil(winner([soon, quota("low", 19.99, 0.1), quota("past", 100, 0)]))
    XCTAssertEqual(winner([soon, quota("later", 50, 2)]), "later")
    XCTAssertEqual(winner([soon, quota("a", 40, 2)]), "z")
    XCTAssertEqual(winner([soon, quota("a", 20, 0.5)]), "a")
  }
}
