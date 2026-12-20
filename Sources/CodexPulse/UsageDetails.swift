import AppKit
import PulseCore
import SwiftUI

struct UsageDetails: View {
    let snapshot: MeterSnapshot
    let sessionTitle: String
    let source: SessionSelectionSource
    let locked: Bool
    let canPin: Bool
    let isRecoveringTurn: Bool
    let quotas: [QuotaWindow]
    let totalMode: Bool
    let performance: PerformanceReport
    let speedGrade: PulseGrade
    let onSpeedChange: @MainActor @Sendable (Bool) -> Void
    let onTogglePin: () -> Void
    let onOptions: () -> Void
    var connectionNotice: String? = nil
    var onReconnect: (() -> Void)? = nil
    var onSetDarkMode: (Bool) -> Void = { _ in }
    var summary: PulseSummary?
    var unavailable = false
    var hasUpdate = false
    var onStats: () -> Void = {}
    var onResize: ((CGFloat) -> Void)? = nil

    // Use the property wrapper directly so Command Line Tools need no SwiftUIMacros plugin.
    private typealias PageState = SwiftUI.State<Bool>
    @PageState private var isShowingDetails = false

    private typealias CardState = SwiftUI.State<MenuCard?>
    @CardState private var expanded: MenuCard? = nil

    private let inputColor = Color.blue
    private let outputColor = Color.teal
    @Environment(\.colorScheme) private var scheme

    // Keep the page outside the timeline so a fresh reading preserves the current page and scroll position.
    var body: some View {
        VStack(spacing: 0) {
            header
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                if isShowingDetails {
                    details(now: clock.date)
                } else {
                    overview(now: clock.date)
                }
            }
        }
        .frame(width: 360, height: panelHeight)
        .background(scheme == .dark ? Color(red: 0.095, green: 0.095, blue: 0.105)
                                     : Color(red: 0.94, green: 0.94, blue: 0.96))
        .onChange(of: panelHeight) { _, height in onResize?(height) }
    }

    private var panelHeight: CGFloat {
        guard isShowingDetails else { return 369 }
        let available = (NSScreen.main?.visibleFrame.height ?? 720) - 90
        return min(520, max(260, available))
    }

    private var header: some View {
        HStack(spacing: 4) {
            if isShowingDetails {
                icon("chevron.left", title: pulseText("返回概览", "Back to overview")) {
                    expanded = nil
                    isShowingDetails = false
                }
            }
            Text(verbatim: sessionTitle)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
                .help(sessionTitle + " · " + source.displayTitle)
                .accessibilityValue(source.displayTitle)
            Spacer(minLength: 2)
            if let connectionNotice {
                icon("link", title: connectionNotice, action: onReconnect ?? onOptions)
            }
            icon(scheme == .dark ? "sun.max" : "moon",
                 title: scheme == .dark ? pulseText("切换到浅色", "Switch to light mode")
                                        : pulseText("切换到深色", "Switch to dark mode")) {
                onSetDarkMode(scheme != .dark)
            }
            if locked || canPin {
                icon(locked ? "pin.fill" : "pin",
                     title: locked ? pulseText("解锁并自动跟随会话", "Unpin and follow the active session")
                                   : pulseText("锁定当前会话", "Pin this session"),
                     active: locked, action: onTogglePin)
            }
            icon("ellipsis", title: pulseText("会话与显示选项", "Session and display options"), action: onOptions)
        }
        .padding(.leading, isShowingDetails ? 10 : 18)
        .padding(.trailing, 12)
        .frame(height: 44)
    }

    private func icon(_ name: String, title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? ink(.good) : .secondary)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private var speed: MenuSpeed {
        MenuSpeed(snapshot, totalMode: totalMode, speedGrade: speedGrade, thresholds: performance.daily.thresholds)
    }

    private var speedTitle: String {
        if !isShowingDetails {
            if speed.kind == .turnAverage {
                return totalMode ? pulseText("本轮总均速", "Avg total") : pulseText("本轮均速", "Turn avg")
            }
            if speed.kind == .waiting, snapshot.activeTurnStart != nil {
                return pulseText("等待输出", "Awaiting output")
            }
        }
        return totalMode ? pulseText("总消耗速度", "Total rate") : pulseText("输出速度", "Output speed")
    }

    private var speedStatus: String {
        if speed.kind == .waiting {
            if snapshot.turnEnded { return pulseText("暂无均速", "No average") }
            return snapshot.activeTurnStart != nil ? pulseText("等待输出", "Awaiting output") : pulseText("采样中", "Sampling")
        }
        if speed.kind == .turnAverage { return pulseText("本轮均速", "Turn avg") }
        if speed.kind == .estimated { return pulseText("区间估算", "Estimate") }
        if totalMode { return pulseText("实时", "Live") }
        if speed.grade != .neutral && performance.daily.thresholds.grade(speed.rate) != speed.grade {
            return pulseText("确认中", "Checking")
        }
        return speed.grade.label(pulseText("较快", "Fast"), pulseText("正常", "Normal"),
                                 pulseText("偏慢", "Slow"), pulseText("采样中", "Sampling"))
    }

    private var usageGrade: PulseGrade { Grades.turn(snapshot.turnTotal) }
    private var cacheGrade: PulseGrade { Grades.cache(snapshot.cachePercent, turnNumber: performance.turnNumber) }
    private var usageTitle: String { pulseText("本轮用量", "This turn") }
    private var cacheTitle: String { pulseText("缓存命中率", "Cache hit") }
    private var usageStatus: String {
        usageGrade.label(pulseText("轻量", "Light"), pulseText("常规", "Typical"),
                         pulseText("较高", "High"), pulseText("待上报", "Pending"))
    }
    private var cacheStatus: String {
        let warm = snapshot.cachePercent != nil && (1...2).contains(performance.turnNumber)
        return cacheGrade.label(pulseText("优秀", "High"), pulseText("正常", "Normal"),
                                pulseText("偏低", "Low"), warm ? pulseText("预热中", "Warm-up") : pulseText("采样中", "Sampling"))
    }
    private var speedText: String {
        let prefix = speed.kind == .estimated ? "≈" : ""
        if let rate = speed.rate, rate >= 10_000, let tokens = Int(exactly: rate.rounded(.down)) {
            return prefix + Self.compactTokens(tokens)
        }
        return prefix + Self.reading(speed.rate)
    }

    private func period(_ title: String, _ amount: PulseTotal?) -> some View {
        let net = summary?.net == true
        let value = amount?.tokens(net: net)
        let cost = amount?.cost(net: net) ?? "—"
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text((value.map(PulseTotal.compact) ?? "—") + " tok")
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
            Text(verbatim: cost).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help((value?.formatted() ?? "—") + " tok · " + pulseText("预估 ", "Estimated ") + cost)
    }

    private var usageHistory: some View {
        let note = unavailable ? pulseText("不可用", "Unavailable")
            : summary?.partial != false ? pulseText("整理中", "Indexing")
            : summary?.net == true ? pulseText("扣除缓存", "Net tokens") : pulseText("全部", "All tokens")
        return Button(action: onStats) {
            HStack(spacing: 8) {
                period(pulseText("今日", "Today"), summary?.today)
                period(pulseText("本月", "Month"), summary?.month)
                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 4) {
                        if hasUpdate { Circle().fill(Color.red).frame(width: 6, height: 6) }
                        Text(pulseText("统计", "Usage")).font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }.foregroundStyle(ink(.good))
                    Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
                }.fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 72).contentShape(Rectangle())
            .cardSurface()
        }
        .buttonStyle(.plain)
        .help(pulseText("查看用量与预估美元成本，+ 表示仅部分计价", "Usage and estimated USD. + means partially priced."))
    }

    private func overview(now: Date) -> some View {
        VStack(spacing: 9) {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    metric(speedTitle, value: speedText, unit: "tok/s", grade: speed.grade, status: speedStatus)
                    metric(usageTitle, value: Self.compactTokens(snapshot.turnTotal), unit: "tok",
                           grade: usageGrade, status: usageStatus)
                        .help(usageStatus + " · " + count(snapshot.turnTotal) + " tok")
                    metric(cacheTitle, value: Self.reading(snapshot.cachePercent, suffix: "%"),
                           grade: cacheGrade, status: cacheStatus)
                }
                trend(now: now, compact: true)
            }
            .padding(.horizontal, 14)
            .frame(height: 146)
            .cardSurface()

            usageHistory
            if quotas.isEmpty {
                Text(pulseText("暂无额度记录", "No limits reported yet"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .cardSurface()
            } else {
                limitMeters(now: now)
                    .padding(.horizontal, 14).frame(height: 46)
                    .cardSurface()
            }
            HStack {
                if !quotas.isEmpty {
                    Text(verbatim: reportTime(now: now))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Button { isShowingDetails = true } label: {
                    HStack(spacing: 4) {
                        Text(pulseText("详情", "Details")).font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(ink(.good))
                    .frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .padding(.horizontal, 5)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func metric(_ title: String, value: String, unit: String? = nil,
                        grade: PulseGrade, status: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.85)
            CardNumber(text: value, unit: unit, size: 21, ink: ink(grade))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, unit, status].compactMap { $0 }.joined(separator: " "))
        .help(status)
    }

    private func details(now: Date) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 10) {
                    speedCard(now: now).id(MenuCard.speed)
                    usageCards.id(MenuCard.usage)
                    todayCard.id(MenuCard.today)
                    quotaCard(now: now).id(MenuCard.quota)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: expanded) { _, card in
                // Keep newly disclosed rows reachable on smaller displays without
                // resizing the popover on every live refresh.
                switch card {
                case .usage, .cache: proxy.scrollTo(MenuCard.usage, anchor: .top)
                case .today: proxy.scrollTo(MenuCard.today, anchor: .top)
                case .quota: proxy.scrollTo(MenuCard.quota, anchor: .bottom)
                case .speed, nil: proxy.scrollTo(MenuCard.speed, anchor: .top)
                }
            }
        }
    }

    private func trend(now: Date, compact: Bool) -> some View {
        TrendView(samples: snapshot.history, totalMode: totalMode, now: now,
                  lastRateAt: snapshot.lastRateAt, compact: compact, live: speed.kind == .recent)
    }

    private func speedCard(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                CardToggle(card: .speed, selection: $expanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: speedTitle).font(.system(size: 13, weight: .semibold))
                            Image(systemName: expanded == .speed ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            CardNumber(text: speedText, unit: "tok/s", size: 30, ink: ink(speed.grade))
                            if speed.kind != .waiting || snapshot.activeTurnStart != nil {
                                Text(verbatim: speedStatus).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ink(speed.grade))
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                // Swift 6.3 can crash compiling a direct actor-isolated setter here.
                Picker(pulseText("速度指标", "Speed metric"), selection: Binding(
                    get: { totalMode }, set: { value in onSpeedChange(value) }
                )) {
                    Text(pulseText("输出", "Output")).tag(false)
                    Text(pulseText("总消耗", "Total")).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 110)
            }
            .frame(height: 60)
            trend(now: now, compact: false).padding(.top, 8)
            if expanded == .speed {
                speedInfo(now: now).padding(.top, 14)
            }
        }
        .padding(14)
        .cardSurface()
    }

    private func speedInfo(now: Date) -> some View {
        let limits = performance.daily.thresholds
        let low = Self.reading(limits.low), high = Self.reading(limits.high)
        return VStack(alignment: .leading, spacing: 9) {
            if totalMode {
                Text(pulseText("总消耗包含输入和输出，不参与输出速度分档。",
                               "The total includes input and output. Only output speed is graded."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                bandRow(.caution, pulseText("偏慢", "Slow"), "< \(low) tok/s")
                bandRow(.normal, pulseText("正常", "Normal"), pulseText("\(low) 至不足 \(high) tok/s", "\(low) to <\(high) tok/s"))
                bandRow(.good, pulseText("较快", "Fast"), "≥ \(high) tok/s")
                Text(pulseText("实测速率按近 7 天分档，连续 3 次才换色。≈ 表示估算，输入栏还会参考回复文字的增长速度。",
                               "Measured colors use the prior week and change after three readings. ≈ marks an estimate. The composer can also use visible reply growth."))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if let time = snapshot.lastRateAt {
                Text(verbatim: pulseText("更新于", "Updated ") + Self.relative(time, now: now))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).help(Self.dateTime(time))
            }
        }
    }

    private func bandRow(_ grade: PulseGrade, _ title: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: title).foregroundStyle(ink(grade))
            Spacer(minLength: 4)
            Text(verbatim: value).monospacedDigit()
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }

    private var usageCards: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                smallCard(.usage, title: usageTitle, value: Self.compactTokens(snapshot.turnTotal, places: 2),
                          unit: "tok", grade: usageGrade, status: usageStatus)
                smallCard(.cache, title: cacheTitle, value: Self.reading(snapshot.cachePercent, suffix: "%"),
                          grade: cacheGrade, status: cacheStatus)
            }
            if expanded == .usage {
                turnSection.padding(14).cardSurface()
            }
            if expanded == .cache {
                VStack(alignment: .leading, spacing: 10) {
                    statusHeader(pulseText("会话缓存", "Session cache"), status: cacheStatus, grade: cacheGrade)
                    bandRow(.caution, pulseText("偏低", "Low"), "< 90%")
                    bandRow(.normal, pulseText("正常", "Normal"), pulseText("90% 至不足 98%", "90% to <98%"))
                    bandRow(.good, pulseText("优秀", "High"), "≥ 98%")
                    Text(pulseText("按当前会话累计输入计算。前两轮命中率偏低时显示预热中。",
                                   "Based on cumulative input in this session. Low readings get a two-turn warm-up."))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .padding(14).cardSurface()
            }
        }
    }

    private func smallCard(_ card: MenuCard, title: String, value: String, unit: String? = nil,
                           grade: PulseGrade, status: String) -> some View {
        CardToggle(card: card, selection: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: title, open: expanded == card)
                CardNumber(text: value, unit: unit, ink: ink(grade))
            }
            .frame(height: 50)
            .padding(14)
            .cardSurface()
            .accessibilityElement(children: .combine)
            .accessibilityLabel([title, value, unit, status].compactMap { $0 }.joined(separator: " "))
        }
        .help(status)
    }

    private func statusHeader(_ title: String, status: String, grade: PulseGrade) -> some View {
        HStack {
            sectionTitle(title)
            Spacer()
            Text(verbatim: status).font(.system(size: 12, weight: .medium)).foregroundStyle(ink(grade))
        }
    }

    private var canCompare: Bool {
        performance.ready && performance.model != nil && performance.effort != nil
    }

    private var todayCard: some View {
        let day = performance.daily
        let output = canCompare ? day.qualifiedChangePercent : nil
        let wait = canCompare ? day.firstTokenChangePercent : nil
        let caption: String = if !performance.ready {
            pulseText("正在统计", "Calculating")
        } else if !canCompare {
            pulseText("等待模型信息", "Waiting for model")
        } else if output == nil && wait == nil {
            pulseText("样本不足", "Not enough data")
        } else if output == nil || wait == nil {
            pulseText("部分样本不足", "Limited data")
        } else {
            pulseText("对比过去 7 天", "vs. prior 7 days")
        }
        return VStack(alignment: .leading, spacing: 14) {
            CardToggle(card: .today, selection: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(title: pulseText("今日表现", "Today"), open: expanded == .today, caption: caption)
                    HStack(spacing: 18) {
                        dailyMetric(pulseText("输出速度", "Output speed"), value: day.todayMedian, unit: "tok/s",
                                    change: output, grade: day.grade)
                        dailyMetric(pulseText("首个 token 等待", "First token"), value: day.firstTokenMedian,
                                    unit: pulseText("秒", "s"), change: wait, grade: day.firstTokenGrade)
                    }
                }
                .frame(height: 72)
            }
            if expanded == .today && !canCompare {
                Text(pulseText("收集到相同模型和推理强度的记录后，会在这里显示过去 7 天的对比。",
                               "The comparison will appear when records for the same model and effort are available."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if expanded == .today {
                VStack(alignment: .leading, spacing: 13) {
                    Text(verbatim: modelDescription).font(.system(size: 12)).foregroundStyle(.secondary)
                    historyRow(pulseText("输出速度", "Output speed"), history: day.historyMedian,
                               unit: "tok/s", change: output, grade: day.grade,
                               turns: day.turns, sessions: day.sessions, past: day.historyTurns)
                    historyRow(pulseText("首个 token 等待", "First token"), history: day.firstTokenHistoryMedian,
                               unit: pulseText("秒", "s"), change: wait, grade: day.firstTokenGrade,
                               turns: day.firstTokenTurns, sessions: day.firstTokenSessions, past: day.firstTokenHistoryTurns)
                    if output != nil && wait != nil {
                        Text(pulseText("比较相同模型和推理强度的中位数。速度越高越好，等待越短越好。",
                                       "Medians use the same model and effort. Higher speed and shorter waits are better."))
                    } else {
                        Text(pulseText("每项需今日至少 5 轮、2 个会话，过去 7 天至少 10 轮。",
                                       "Each metric needs 5 turns in 2 sessions today and 10 in the prior week."))
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(14).cardSurface()
    }

    private func dailyMetric(_ title: String, value: Double?, unit: String, change: Double?,
                             grade: PulseGrade) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: title).foregroundStyle(.secondary)
                if change != nil {
                    Text(verbatim: comparisonLabel(grade)).foregroundStyle(ink(grade))
                }
            }
            .font(.system(size: 11.5)).lineLimit(1).minimumScaleFactor(0.85)
            CardNumber(text: Self.medianReading(value), unit: unit, size: 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func comparisonLabel(_ grade: PulseGrade) -> String {
        grade.label(pulseText("较快", "Faster"), pulseText("正常", "Normal"),
                    pulseText("偏慢", "Slower"), pulseText("待确认", "Checking"))
    }

    private func historyRow(_ title: String, history: Double?, unit: String, change: Double?,
                            grade: PulseGrade, turns: Int, sessions: Int, past: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(verbatim: title).foregroundStyle(Color.primary)
                Spacer()
                if let change, change.isFinite {
                    let percent = change.formatted(.number.precision(.fractionLength(0...1))
                        .sign(strategy: .always(includingZero: false)))
                    Text(verbatim: comparisonLabel(grade) + " " + percent + "%").foregroundStyle(ink(grade))
                } else if canCompare && (performance.daily.qualifiedChangePercent != nil || performance.daily.firstTokenChangePercent != nil) {
                    Text(pulseText("样本不足", "Not enough data"))
                }
            }
            .font(.system(size: 12, weight: .medium))
            HStack {
                Text(pulseText("过去 7 天中位数", "Prior 7-day median"))
                Spacer()
                Text(verbatim: Self.medianReading(history) + (history == nil ? "" : " " + unit))
                    .foregroundStyle(Color.primary)
            }
            let recent = sessions == 1 ? "1 session" : "\(sessions) sessions"
            let count = turns == 1 ? "1 turn" : "\(turns) turns"
            let week = past == 1 ? "1 turn" : "\(past) turns"
            Text(verbatim: pulseText("今日 \(turns) 轮 · \(sessions) 个会话　过去 7 天 \(past) 轮",
                                     "Today \(count) in \(recent) · Prior week \(week)"))
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func limitMeters(now: Date) -> some View {
        HStack(spacing: 18) {
            ForEach(orderedQuotas.prefix(2), id: \.windowMinutes) { quota in
                limitMeter(quota, now: now).frame(maxWidth: .infinity)
            }
        }
    }

    private func quotaCard(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            CardToggle(card: .quota, selection: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(title: pulseText("可用额度", "Usage limits"), open: expanded == .quota,
                              caption: reportTime(now: now, short: true))
                    if !quotas.isEmpty { limitMeters(now: now) }
                }
                .frame(height: 52)
            }
            if expanded == .quota {
                ForEach(orderedQuotas, id: \.windowMinutes) { quota in
                    quotaRow(quota, now: now)
                }
                Text(pulseText("额度来自最近一次上报，其他设备上的使用也会影响余额。",
                               "Limits reflect the last report. Activity on other devices can change the balance."))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(14).cardSurface()
    }

    private var orderedQuotas: [QuotaWindow] {
        quotas.sorted { $0.windowMinutes < $1.windowMinutes }
    }

    private func reportTime(now: Date, short: Bool = false) -> String {
        guard let oldest = quotas.map(\.reportedAt).min() else {
            return pulseText("暂无额度记录", "No limits reported yet")
        }
        if quotas.contains(where: { $0.freshness(at: now) == .clockSkew }) {
            return pulseText("上报时间异常", "Check the report time")
        }
        let age = Self.relative(oldest, now: now)
        let stale = quotas.contains { $0.freshness(at: now) == .stale }
        if short {
            return pulseText(age + "上报", (stale ? "Last report " : "Reported ") + age)
        }
        return pulseText("额度上报 · " + age, (stale ? "Last report " : "Limits reported ") + age)
    }

    private func limitMeter(_ quota: QuotaWindow, now: Date) -> some View {
        let freshness = quota.freshness(at: now)
        let remaining = max(0, min(100, 100 - quota.usedPercent))
        let percent = remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        let value = switch freshness {
        case .current: pulseText(percent, percent + " left")
        case .stale: pulseText("上次 " + percent, percent + " left")
        case .expired: pulseText("待更新", "Expired")
        case .clockSkew: "—"
        }
        let title = Self.windowName(quota.windowMinutes, summary: true)
        let current = freshness == .current
        return VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: title).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(verbatim: value).monospacedDigit().fontWeight(.medium)
                    .foregroundStyle(current ? Color.primary : .secondary)
            }
            .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { space in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        if current || freshness == .stale {
                            Capsule().fill(current ? Color.accentColor.opacity(0.8) : .secondary)
                                .frame(width: space.size.width * remaining / 100)
                        }
                    }
            }
            .frame(height: 3)
        }
        .accessibilityElement(children: .combine)
        .help(pulseText("上报时间 ", "Reported ") + Self.dateTime(quota.reportedAt))
    }

    // A darker palette on light materials keeps the small grade labels legible.
    private func ink(_ grade: PulseGrade) -> Color {
        switch grade {
        case .good: scheme == .dark ? Color(red: 0.46, green: 0.73, blue: 1) : Color(red: 0.06, green: 0.35, blue: 0.73)
        case .normal: scheme == .dark ? Color(red: 0.42, green: 0.84, blue: 0.60) : Color(red: 0.03, green: 0.42, blue: 0.24)
        case .caution: scheme == .dark ? Color(red: 1, green: 0.69, blue: 0.36) : Color(red: 0.66, green: 0.29, blue: 0)
        case .neutral: .secondary
        }
    }

    private static func compactTokens(_ value: Int?, places: Int = 1) -> String {
        guard let value, value >= 0 else { return "—" }
        if value < 1_000 { return String(value) }
        let units = ["K", "M", "B", "T", "P", "E"]
        var scaled = Double(value)
        for unit in units {
            scaled /= 1_000
            if scaled < 1_000 {
                return scaled.formatted(.number.precision(.fractionLength(0...places)).rounded(rule: .down)) + unit
            }
        }
        return String(value)
    }

    // Keep displayed numbers on the same side of a boundary as their grade.
    private static func reading(_ number: Double?, suffix: String = "") -> String {
        guard let number, number.isFinite, number >= 0 else { return "—" }
        if number > 0 && number < 0.1 { return "<0.1" + suffix }
        return number.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down)) + suffix
    }

    private static func medianReading(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private var modelDescription: String {
        let effort = switch performance.effort?.lowercased() {
        case "none": pulseText("关闭", "Off")
        case "minimal": pulseText("最低", "Minimal")
        case "low": pulseText("低", "Low")
        case "medium": pulseText("中", "Medium")
        case "high": pulseText("高", "High")
        case "xhigh": pulseText("超高", "Extra high")
        case "max": pulseText("最高", "Max")
        default: performance.effort ?? pulseText("未知", "Unknown")
        }
        let model = performance.model ?? pulseText("模型未知", "Unknown model")
        return model + " · " + pulseText("推理强度 " + effort, effort + " effort")
    }

    private func quotaRow(_ quota: QuotaWindow, now: Date) -> some View {
        let freshness = quota.freshness(at: now)
        let note: String? = switch freshness {
        case .current: nil
        case .stale: pulseText("至少 15 分钟未更新", "15+ min old")
        case .expired: pulseText("已到重置时间", "Reset time passed")
        case .clockSkew: pulseText("上报时间异常", "Check clock")
        }
        let remaining = max(0, min(100, 100 - quota.usedPercent))
        let value = remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        let reset = quota.resetsAt.map {
            let time = Self.dateTime($0)
            return pulseText(time + " 重置", (freshness == .expired ? "Reset time " : "Resets ") + time)
        } ?? pulseText("重置时间未知", "Reset time unknown")
        let reported = freshness == .clockSkew ? Self.dateTime(quota.reportedAt) : Self.relative(quota.reportedAt, now: now)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: Self.windowName(quota.windowMinutes))
                Spacer(minLength: 4)
                if let note {
                    Text(verbatim: note).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Text(verbatim: freshness == .current ? pulseText("剩余 " + value, value + " left")
                                                     : pulseText("当时剩余 " + value, value + " left at report"))
                    .fontWeight(.medium).monospacedDigit()
                    .foregroundStyle(freshness == .current ? Color.primary : .secondary)
            }
            .font(.system(size: 12))
            Text(verbatim: reset + pulseText(" · 上报于", " · Reported ") + reported)
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .help(pulseText("上报时间 ", "Reported ") + Self.dateTime(quota.reportedAt))
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }

    private var turnSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle(pulseText("用量明细", "Turn details"))
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: count(snapshot.turnTotal))
                        .font(.system(size: 18, weight: .semibold)).monospacedDigit()
                    if snapshot.turnTotal != nil {
                        Text("tok").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if snapshot.turnTotal == nil {
                Text(verbatim: snapshot.turnState.statusText(recovering: isRecoveringTurn))
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 3)
            }
            splitBar.frame(height: 3).padding(.top, 7).accessibilityHidden(true)
            HStack {
                splitLabel(pulseText("输入", "Input"), value: snapshot.turnInput, color: inputColor)
                Spacer()
                splitLabel(pulseText("输出", "Output"), value: snapshot.turnOutput, color: outputColor)
            }
            .padding(.top, 6)
            VStack(spacing: 9) {
                detailRow(pulseText("未缓存输入", "Uncached input"), count(snapshot.turnUncachedInput), unit: "tok",
                          help: pulseText("本轮输入 token 减去本轮命中缓存的输入 token", "Input tokens minus cached input for this turn"))
                detailRow(pulseText("首个 token 等待", "Time to first token"), latency,
                          help: pulseText("Codex 在本轮结束时记录的首次 token 等待时间", "First-token wait reported when the turn finished"))
                detailRow(pulseText("会话累计", "Session total"), count(snapshot.total), unit: "tok",
                          help: pulseText("当前会话累计的 token", "Cumulative tokens for this session"))
                detailRow(pulseText("上下文占用", "Context used"), context,
                          help: pulseText("最近一次模型调用的 token 数占上下文窗口的比例", "Share of the context window used by the last model call"))
            }
            .padding(.top, 14)
            statusHeader(pulseText("本轮分档", "Usage band"), status: usageStatus, grade: usageGrade)
                .padding(.top, 14)
            Text(pulseText("低于 100 万为轻量，达到 800 万为较高，其余为常规。",
                           "Light under 1M tokens. High at 8M or more. Typical in between."))
                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 6)
        }
    }

    private var splitBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let input = snapshot.turnInput, let output = snapshot.turnOutput,
                   input >= 0, output >= 0, Double(input) + Double(output) > 0 {
                    let ratio = Double(input) / (Double(input) + Double(output))
                    ZStack(alignment: .leading) {
                        Rectangle().fill(outputColor)
                        Rectangle().fill(inputColor).frame(width: geometry.size.width * ratio)
                    }
                    .clipShape(Capsule())
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(verbatim: title).font(.system(size: 13, weight: .semibold))
    }

    private func splitLabel(_ title: String, value: Int?, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5).accessibilityHidden(true)
            Text(verbatim: title).foregroundStyle(.secondary)
            Text(verbatim: count(value)).monospacedDigit()
        }
        .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
        .accessibilityElement(children: .combine)
    }

    private func detailRow(_ title: String, _ value: String, unit: String? = nil, help: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: title).foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 3) {
                Text(verbatim: value).monospacedDigit()
                if value != "—", let unit { Text(verbatim: unit).foregroundStyle(.secondary) }
            }
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine).help(help)
    }

    private func count(_ value: Int?) -> String {
        value?.formatted(.number.locale(Self.displayLocale)) ?? "—"
    }

    private var latency: String {
        guard let seconds = snapshot.firstTokenSeconds else { return "—" }
        if seconds < 1 {
            return (seconds * 1000).formatted(.number.precision(.fractionLength(0))) + " ms"
        }
        return seconds.formatted(.number.precision(.fractionLength(0...2))) + " s"
    }

    private var context: String {
        snapshot.contextPercent.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "—"
    }

    private static func relative(_ date: Date, now: Date) -> String {
        guard let seconds = Int(exactly: now.timeIntervalSince(date).rounded(.down)) else { return "—" }
        if seconds < 1 { return pulseText("刚刚", "just now") }
        if seconds < 60 { return pulseText("\(seconds) 秒前", "\(seconds)s ago") }
        if seconds < 3600 { return pulseText("\(seconds / 60) 分钟前", "\(seconds / 60) min ago") }
        if seconds < 86400 { return pulseText("\(seconds / 3600) 小时前", "\(seconds / 3600) hr ago") }
        let days = seconds / 86400
        return pulseText("\(days) 天前", days == 1 ? "1 day ago" : "\(days) days ago")
    }

    private static var displayLocale: Locale {
        Locale(identifier: PulseLanguage.current == .english ? "en_US" : "zh_CN")
    }

    private static func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.locale(displayLocale).month().day().hour().minute())
    }

    private static func windowName(_ minutes: Int, summary: Bool = false) -> String {
        let ending = pulseText(summary ? "剩余" : "额度", " limit")
        if minutes == 10_080 { return pulseText("每周", "Weekly") + ending }
        if minutes > 0, minutes.isMultiple(of: 1_440) {
            return pulseText("\(minutes / 1_440) 天", "\(minutes / 1_440)-day") + ending
        }
        if minutes > 0, minutes.isMultiple(of: 60) {
            return pulseText("\(minutes / 60) 小时", "\(minutes / 60)-hour") + ending
        }
        return pulseText("\(minutes) 分钟", "\(minutes)-minute") + ending
    }
}

private extension PulseGrade {
    func label(_ good: String, _ normal: String, _ caution: String, _ neutral: String) -> String {
        switch self {
        case .good: good
        case .normal: normal
        case .caution: caution
        case .neutral: neutral
        }
    }
}
