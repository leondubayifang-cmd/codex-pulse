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
    var onResize: ((CGFloat) -> Void)? = nil

    // Use the property wrapper directly so Command Line Tools need no SwiftUIMacros plugin.
    private typealias PageState = SwiftUI.State<Bool>
    @PageState private var isShowingDetails = false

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
        .onChange(of: panelHeight) { _, height in onResize?(height) }
    }

    private var panelHeight: CGFloat {
        guard isShowingDetails else { return 268 }
        let available = (NSScreen.main?.visibleFrame.height ?? 720) - 90
        return min(724, max(260, available))
    }

    private var header: some View {
        HStack(spacing: 4) {
            if isShowingDetails {
                icon("chevron.left", title: pulseText("返回概览", "Back to overview")) {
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

    private func overview(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            currentMetrics
                .padding(.top, 5)
            TrendView(samples: snapshot.history, totalMode: totalMode, now: now,
                      lastRateAt: snapshot.lastRateAt, compact: true, live: snapshot.rateKind == .recent)
                .padding(.top, 12)
            Spacer(minLength: 2)
            if !quotas.isEmpty {
                HStack(spacing: 22) {
                    ForEach(orderedQuotas.prefix(2), id: \.windowMinutes) { quota in
                        limitMeter(quota, now: now)
                    }
                }
                .padding(.bottom, 8)
            }
            HStack(spacing: 8) {
                Text(verbatim: reportTime(now: now))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button { isShowingDetails = true } label: {
                    HStack(spacing: 4) {
                        Text(pulseText("详情", "Details")).font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(ink(.good))
                    .frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 9)
    }

    private func details(now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                currentMetrics
                speedLegend.padding(.top, 10)
                sectionDivider
                dailySection
                sectionDivider
                trendSection(now: now)
                sectionDivider
                turnSection
                sectionDivider
                quotaSection(now: now)
            }
            .padding(.horizontal, 18)
            .padding(.top, 5)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var orderedQuotas: [QuotaWindow] {
        quotas.sorted { $0.windowMinutes < $1.windowMinutes }
    }

    private func reportTime(now: Date) -> String {
        guard let oldest = quotas.map(\.reportedAt).min() else {
            return pulseText("暂无额度记录", "No limits reported yet")
        }
        if quotas.contains(where: { $0.freshness(at: now) == .clockSkew }) {
            return pulseText("额度上报时间异常", "Check the limit report time")
        }
        let age = Self.relative(oldest, now: now)
        let stale = quotas.contains { $0.freshness(at: now) == .stale }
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

    private var currentMetrics: some View {
        let turn = Grades.turn(snapshot.turnTotal)
        let cache = Grades.cache(snapshot.cachePercent, turnNumber: performance.turnNumber)
        let speed = snapshot.rateKind == .recent ? speedGrade : .neutral
        let rate = snapshot.rateKind == .waiting ? nil : snapshot.outputRate
        let previous = snapshot.rateKind == .lastAverage && rate != nil
        let changing = speed != .neutral && performance.daily.thresholds.grade(rate) != speed
        let idle = previous ? pulseText("上次", "Last") : pulseText("采样中", "Sampling")
        let speedStatus = changing ? pulseText("确认中", "Checking")
            : speed.label(pulseText("较快", "Fast"), pulseText("正常", "Normal"), pulseText("偏慢", "Slow"), idle)
        let warmingUp = snapshot.cachePercent != nil && (1...2).contains(performance.turnNumber)
        let cacheStatus = warmingUp ? pulseText("预热中", "Warm-up") : pulseText("采样中", "Sampling")
        let outputTitle = previous && !isShowingDetails ? pulseText("上次输出", "Last output") : pulseText("输出速度", "Output")
        let turnValue = isShowingDetails ? count(snapshot.turnTotal) : Self.compactTokens(snapshot.turnTotal)
        return HStack(alignment: .top, spacing: isShowingDetails ? 7 : 10) {
            metric(outputTitle, value: Self.reading(rate), unit: "tok/s", grade: speed, status: speedStatus,
                   live: snapshot.rateKind == .recent)
                .frame(width: isShowingDetails ? 98 : 106)
                .help(pulseText("每秒输出的 token 数。连续 3 次采样落在新档位才切换颜色。上次速度只作参考。",
                                "Output tokens per second. Three consecutive readings in a new band change the color. Last shows the previous average."))
            metric(pulseText("本轮用量", "This turn"), value: turnValue, unit: "tok", grade: turn,
                   status: turn.label(pulseText("轻量", "Light"), pulseText("常规", "Typical"),
                                      pulseText("较高", "High"), pulseText("待上报", "Pending")))
                .frame(width: isShowingDetails ? 113 : 106)
                .help(pulseText("低于 100 万为轻量，100 万至不足 800 万为常规，800 万及以上为较高。",
                                "Light below 1M tokens, typical from 1M to under 8M, high at 8M or more."))
            metric(isShowingDetails ? pulseText("缓存", "Cache") : pulseText("缓存命中率", "Cache hit"), value: Self.reading(snapshot.cachePercent, suffix: "%"), grade: cache,
                   status: cache.label(pulseText("优秀", "High"), pulseText("正常", "Normal"),
                                       pulseText("偏低", "Low"), cacheStatus))
                .help(pulseText("会话累计缓存命中率。低于 90% 为偏低，90% 至不足 98% 为正常，98% 及以上为优秀。前两轮偏低时只提示预热。",
                                "Session cache hit rate. Low below 90%, normal from 90% to under 98%, high at 98% or more. Low readings get a two-turn warm-up."))
        }
    }

    private static func compactTokens(_ value: Int?) -> String {
        guard let value, value >= 0 else { return "—" }
        if value < 1_000 { return String(value) }
        let units = ["K", "M", "B", "T", "P", "E"]
        var scaled = Double(value)
        for unit in units {
            scaled /= 1_000
            if scaled < 1_000 {
                return scaled.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down)) + unit
            }
        }
        return String(value)
    }

    private var speedLegend: some View {
        let limits = performance.daily.thresholds
        let low = Self.reading(limits.low), high = Self.reading(limits.high)
        return HStack(spacing: 6) {
            Text(pulseText("输出分档", "Bands")).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: pulseText("偏慢", "Slow") + " < \(low)").foregroundStyle(ink(.caution))
            Spacer(minLength: 0)
            Text(verbatim: pulseText("正常 \(low) 至不足 \(high)", "Normal \(low) to <\(high)")).foregroundStyle(ink(.normal))
            Spacer(minLength: 0)
            Text(verbatim: pulseText("较快", "Fast") + " ≥ \(high)").foregroundStyle(ink(.good))
            Text("tok/s").foregroundStyle(.secondary)
        }
        .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .help(pulseText("按同模型、同推理强度的过去 7 天输出速度调整分档。历史不足 10 轮时使用默认分档。",
                        "Bands use the last seven days at this model and effort. Defaults apply below ten turns."))
    }

    private func metric(_ title: String, value: String, unit: String? = nil,
                        grade: PulseGrade, status: String, live: Bool = false) -> some View {
        let tint = ink(grade)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: title).font(.system(size: 12)).foregroundStyle(.secondary)
                if isShowingDetails {
                    Text(verbatim: status).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
                } else if live {
                    Circle().fill(tint).frame(width: 5, height: 5)
                        .alignmentGuide(.firstTextBaseline) { _ in 7 }
                        .accessibilityHidden(true)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value)
                    .font(.system(size: isShowingDetails ? 17 : 24, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(tint)
                if let unit, value != "—" {
                    Text(verbatim: unit).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, unit, status].compactMap { $0 }.joined(separator: " "))
    }

    // Keep displayed numbers on the same side of a boundary as their grade.
    private static func reading(_ number: Double?, suffix: String = "") -> String {
        guard let number, number.isFinite, number >= 0 else { return "—" }
        if number > 0 && number < 0.1 { return "<0.1" + suffix }
        return number.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down)) + suffix
    }

    private var dailySection: some View {
        let day = performance.daily
        let hasContext = performance.model != nil && performance.effort != nil
        let canCompare = performance.ready && hasContext
        let outputReady = canCompare && day.turns >= 5 && day.sessions >= 2 && day.historyTurns >= 10
        let waitReady = canCompare && day.firstTokenChangePercent != nil
        let criteria = pulseText("每项需今日至少 5 轮、2 个会话，过去 7 天至少 10 轮。",
                                 "Each metric needs 5 turns in 2 sessions today and 10 in the prior week.")
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle(pulseText("今日表现", "Today’s performance")).fixedSize()
                Spacer(minLength: 6)
                Text(verbatim: modelDescription)
                    .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .help(modelDescription + pulseText("。仅比较相同模型、相同推理强度的记录。",
                                                      ". Only this model and effort are compared."))
            }
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 5) {
                GridRow {
                    Text(pulseText("中位数", "Median")).gridColumnAlignment(.leading)
                    Text(pulseText("今日", "Today"))
                    Text(pulseText("过去 7 天", "Prior 7 days"))
                    Text(pulseText("变化", "Change"))
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                comparisonRow(pulseText("输出速度", "Output"), unit: "tok/s",
                              current: day.todayMedian, history: day.historyMedian,
                              change: outputReady ? day.changePercent : nil, grade: day.grade)
                    .help(pulseText("输出越高越快。达到历史的 120% 为较快。低于 80% 且最近 3 轮都低于该值才判偏慢。",
                                    "Higher is faster. Fast at 120% of the baseline. Slow below 80% if the last three turns are also below it."))
                comparisonRow(pulseText("首个 token 等待", "First token"), unit: pulseText("秒", "s"),
                              current: day.firstTokenMedian, history: day.firstTokenHistoryMedian,
                              change: waitReady ? day.firstTokenChangePercent : nil, grade: day.firstTokenGrade)
                    .help(pulseText("等待越短越快。不超过历史的 80% 为较快。超过 120% 且最近 3 轮都超过该值才判偏慢。",
                                    "Shorter is faster. Fast at 80% of the usual first-token wait or less. Slow above 120% if the last three waits also exceed it."))
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            VStack(alignment: .leading, spacing: 2) {
                if !performance.ready {
                    Text(pulseText("正在统计", "Calculating medians"))
                } else if !hasContext {
                    Text(pulseText("等待模型信息", "Waiting for model details"))
                } else {
                    sampleCounts(pulseText("输出", "Output"), day.turns, day.sessions, day.historyTurns)
                    sampleCounts(pulseText("首个 token", "First token"), day.firstTokenTurns,
                                 day.firstTokenSessions, day.firstTokenHistoryTurns)
                    if !outputReady || !waitReady { Text(verbatim: criteria) }
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(.secondary)
            .help(criteria)
        }
    }

    private func comparisonRow(_ title: String, unit: String, current: Double?, history: Double?,
                               change: Double?, grade: PulseGrade) -> some View {
        let status = grade.label(pulseText("较快", "Faster"), pulseText("正常", "Normal"),
                                 pulseText("偏慢", "Slower"), pulseText("待确认", "Checking"))
        let result: String
        if let change, change.isFinite {
            let percent = change.formatted(.number.precision(.fractionLength(0...1))
                .sign(strategy: .always(includingZero: false)))
            result = status + " " + percent + "%"
        } else if performance.ready, performance.model != nil, performance.effort != nil {
            result = pulseText("样本不足", "Not enough data")
        } else {
            result = "—"
        }
        return GridRow(alignment: .firstTextBaseline) {
            Text(verbatim: title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: Self.medianReading(current) + (current == nil ? "" : " " + unit))
                .fontWeight(.semibold)
                .accessibilityLabel(pulseText("今日", "Today") + " " + Self.medianReading(current) + " " + unit)
            Text(verbatim: Self.medianReading(history) + (history == nil ? "" : " " + unit))
                .foregroundStyle(.secondary)
                .accessibilityLabel(pulseText("过去 7 天", "Prior 7 days") + " " + Self.medianReading(history) + " " + unit)
            Text(verbatim: result).font(.system(size: 11, weight: .medium))
                .foregroundStyle(ink(change == nil ? .neutral : grade))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 12)).monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func sampleCounts(_ label: String, _ turns: Int, _ sessions: Int, _ history: Int) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: label).frame(width: 64, alignment: .leading)
            Text(verbatim: pulseText("今日 \(turns) 轮 · \(sessions) 个会话",
                                     "Today \(turns) \(turns == 1 ? "turn" : "turns") · \(sessions) \(sessions == 1 ? "session" : "sessions")"))
            Spacer(minLength: 0)
            Text(verbatim: pulseText("过去 7 天 \(history) 轮", "Prior week \(history) \(history == 1 ? "turn" : "turns")"))
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        .accessibilityElement(children: .combine)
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

    private func trendSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    sectionTitle(pulseText("速度趋势", "Speed trend"))
                    if let time = snapshot.lastRateAt {
                        Text(verbatim: pulseText("更新于", "Updated ") + Self.relative(time, now: now))
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .help(Self.dateTime(time))
                    }
                }
                Spacer()
                Picker(pulseText("速度指标", "Speed metric"), selection: Binding(get: { totalMode }, set: onSpeedChange)) {
                    Text(pulseText("输出", "Output")).tag(false)
                    Text(pulseText("总消耗", "Total")).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 112)
            }
            TrendView(samples: snapshot.history, totalMode: totalMode, now: now,
                      lastRateAt: snapshot.lastRateAt, live: snapshot.rateKind == .recent)
        }
    }

    private func quotaSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle(pulseText("上次上报的额度", "Last reported limits"))
            if quotas.isEmpty {
                Text(pulseText("暂无额度记录", "No limits reported yet")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(orderedQuotas, id: \.windowMinutes) { quota in
                    quotaRow(quota, now: now)
                }
                Text(pulseText("其他设备或客户端的使用可能影响实际余额。", "Activity on other devices or apps may change what’s left."))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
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
                sectionTitle(pulseText("本轮消耗", "Turn usage"))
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
            VStack(spacing: 5) {
                detailRow(pulseText("未缓存输入", "Uncached input"), count(snapshot.turnUncachedInput), unit: "tok",
                          help: pulseText("本轮输入 token 减去本轮命中缓存的输入 token", "Input tokens minus cached input for this turn"))
                detailRow(pulseText("首个 token 等待", "Time to first token"), latency,
                          help: pulseText("Codex 在本轮结束时记录的首次 token 等待时间", "First-token wait reported when the turn finished"))
                detailRow(pulseText("会话累计", "Session total"), count(snapshot.total), unit: "tok",
                          help: pulseText("当前会话累计的 token", "Cumulative tokens for this session"))
                detailRow(pulseText("上下文占用", "Context used"), context,
                          help: pulseText("最近一次模型调用的 token 数占上下文窗口的比例", "Share of the context window used by the last model call"))
            }
            .padding(.top, 10)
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

    private var sectionDivider: some View { Divider().padding(.vertical, 13) }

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
