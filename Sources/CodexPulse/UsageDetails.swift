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

    private let inputColor = Color.blue
    private let outputColor = Color.teal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            if let connectionNotice {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(verbatim: connectionNotice)
                        .lineLimit(1).minimumScaleFactor(0.82).help(connectionNotice)
                    Spacer(minLength: 0)
                    if let onReconnect {
                        Button(pulseText("恢复连接…", "Reconnect…"), action: onReconnect)
                            .controlSize(.small).fixedSize()
                    }
                }
                .font(.system(size: 11))
                .padding(.horizontal, 16).padding(.bottom, 8)
                .frame(height: 32)
            }
            if source != .none || !quotas.isEmpty {
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if source != .none {
                                currentMetrics
                                sectionDivider
                                dailySection
                                sectionDivider
                            }
                            quotaSection(now: clock.date)
                            if source != .none {
                                sectionDivider
                                trendSection(now: clock.date)
                                sectionDivider
                                turnSection
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(width: 396, height: min(fittingHeight, max(220, (NSScreen.main?.visibleFrame.height ?? 720) - 100)))
    }

    private var fittingHeight: CGFloat {
        let notice: CGFloat = connectionNotice == nil ? 0 : 32
        let quotaHeight = CGFloat(quotas.count) * 38
        if source == .none {
            return notice + (quotas.isEmpty ? 60 : min(400, 150 + quotaHeight))
        }
        // Keep the popover stable as samples arrive. Only the body scrolls on small screens.
        return notice + min(710, 624 + quotaHeight)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: sessionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(sessionTitle)
                Text(verbatim: pulseText("用量明细", "Usage") + (source == .none ? "" : " · " + source.displayTitle))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if locked || canPin {
                Button(action: onTogglePin) {
                    Label(locked ? pulseText("解锁", "Unpin") : pulseText("锁定", "Pin"),
                          systemImage: locked ? "pin.slash" : "pin")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .fixedSize()
                .help(locked ? pulseText("恢复自动跟随会话", "Resume automatic session selection")
                             : pulseText("持续查看这个会话的用量", "Keep showing usage for this session"))
            }
            Button(action: onOptions) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16)).frame(width: 23, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pulseText("会话与显示选项", "Session and display options"))
            .help(pulseText("会话与显示选项", "Session and display options"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                metric(pulseText("输出速度", "Output"), value: Self.reading(rate), unit: "tok/s", grade: speed, status: speedStatus)
                    .help(pulseText("每秒输出的 token 数。连续 3 次采样落在新档位才切换颜色。上次速度只作参考。",
                                    "Output tokens per second. Three consecutive readings in a new band change the color. Last shows the previous average."))
                metric(pulseText("本轮消耗", "This turn"), value: count(snapshot.turnTotal), unit: "tok", grade: turn,
                       status: turn.label(pulseText("轻量", "Light"), pulseText("常规", "Typical"),
                                          pulseText("较高", "High"), pulseText("待上报", "Pending")))
                    .frame(width: 132)
                    .help(pulseText("低于 100 万为轻量，100 万至不足 800 万为常规，800 万及以上为较高。",
                                    "Light below 1M tokens, typical from 1M to under 8M, high at 8M or more."))
                metric(pulseText("会话缓存", "Cache"), value: Self.reading(snapshot.cachePercent, suffix: "%"), grade: cache,
                       status: cache.label(pulseText("优秀", "High"), pulseText("正常", "Normal"),
                                           pulseText("偏低", "Low"), cacheStatus))
                    .help(pulseText("会话累计缓存命中率。低于 90% 为偏低，90% 至不足 98% 为正常，98% 及以上为优秀。前两轮偏低时只提示预热。",
                                    "Session cache hit rate. Low below 90%, normal from 90% to under 98%, high at 98% or more. Low readings get a two-turn warm-up."))
            }
            speedLegend
        }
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
        .font(.system(size: 11, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.9)
        .accessibilityElement(children: .combine)
        .help(pulseText("按同模型、同推理强度的过去 7 天输出速度调整分档。历史不足 10 轮时使用默认分档。",
                        "Bands use the last seven days at this model and effort. Defaults apply below ten turns."))
    }

    private func metric(_ title: String, value: String, unit: String? = nil,
                        grade: PulseGrade, status: String) -> some View {
        let tint = ink(grade)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: title).font(.system(size: 12)).foregroundStyle(.secondary)
                Text(verbatim: status).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value)
                    .font(.system(size: 19, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(tint)
                if let unit, value != "—" {
                    Text(verbatim: unit).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
                    .lineLimit(1).truncationMode(.middle)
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
            TrendView(samples: snapshot.history, totalMode: totalMode, now: now, lastRateAt: snapshot.lastRateAt)
        }
    }

    private func quotaSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle(pulseText("上次上报的额度", "Last reported limits"))
            if quotas.isEmpty {
                Text(pulseText("暂无额度记录", "No limits reported yet")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(quotas.sorted { $0.windowMinutes < $1.windowMinutes }, id: \.windowMinutes) { quota in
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

    private var sectionDivider: some View { Divider().padding(.vertical, 9) }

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

    private static func windowName(_ minutes: Int) -> String {
        if minutes == 10_080 { return pulseText("每周额度", "Weekly limit") }
        if minutes > 0, minutes.isMultiple(of: 1_440) {
            return pulseText("\(minutes / 1_440) 天额度", "\(minutes / 1_440)-day limit")
        }
        if minutes > 0, minutes.isMultiple(of: 60) {
            return pulseText("\(minutes / 60) 小时额度", "\(minutes / 60)-hour limit")
        }
        return pulseText("\(minutes) 分钟额度", "\(minutes)-minute limit")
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
