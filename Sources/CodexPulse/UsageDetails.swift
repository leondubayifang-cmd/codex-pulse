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

    private let inputColor = Color.blue
    private let outputColor = Color.teal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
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
        if source == .none { return quotas.isEmpty ? 60 : min(400, 130 + CGFloat(quotas.count) * 38) }
        // Keep the popover stable as samples arrive. Only the body scrolls on small screens.
        return min(690, 610 + CGFloat(quotas.count) * 38)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: sessionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(sessionTitle)
                Text(verbatim: source == .none ? "用量明细" : "用量明细 · \(source.displayTitle)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if locked || canPin {
                Button(action: onTogglePin) {
                    Label(locked ? "解锁" : "锁定", systemImage: locked ? "pin.slash" : "pin")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .fixedSize()
                .help(locked ? "恢复自动跟随会话" : "持续查看这个会话的用量")
            }
            Button(action: onOptions) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16)).frame(width: 23, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("会话与显示选项")
            .help("会话与显示选项")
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
        let speedStatus = changing ? "确认中" : speed.label("较快", "正常", "偏慢", previous ? "上次" : "采样中")
        let warmingUp = snapshot.cachePercent != nil && (1...2).contains(performance.turnNumber)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                metric("输出速度", value: Self.reading(rate), unit: "tok/s", grade: speed, status: speedStatus)
                    .help("每秒输出的 token 数。连续 3 次采样落在新档位才切换颜色。上次速度只作参考。")
                metric("本轮消耗", value: count(snapshot.turnTotal), unit: "tok", grade: turn,
                       status: turn.label("轻量", "常规", "较高", "待上报"))
                    .frame(width: 132)
                    .help("低于 100 万为轻量，100 万至不足 800 万为常规，800 万及以上为较高。")
                metric("会话缓存", value: Self.reading(snapshot.cachePercent, suffix: "%"), grade: cache,
                       status: cache.label("优秀", "正常", "偏低", warmingUp ? "预热中" : "采样中"))
                    .help("会话累计缓存命中率。低于 90% 为偏低，90% 至不足 98% 为正常，98% 及以上为优秀。前两轮偏低时只提示预热。")
            }
            speedLegend
        }
    }

    private var speedLegend: some View {
        let limits = performance.daily.thresholds
        let low = Self.reading(limits.low), high = Self.reading(limits.high)
        return HStack(spacing: 6) {
            Text("输出分档").foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: "偏慢 < \(low)").foregroundStyle(ink(.caution))
            Spacer(minLength: 0)
            Text(verbatim: "正常 \(low) 至不足 \(high)").foregroundStyle(ink(.normal))
            Spacer(minLength: 0)
            Text(verbatim: "较快 ≥ \(high)").foregroundStyle(ink(.good))
            Text("tok/s").foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.9)
        .accessibilityElement(children: .combine)
        .help("按同模型、同推理强度的过去 7 天输出速度调整分档。历史不足 10 轮时使用默认分档。")
    }

    private func metric(_ title: String, value: String, unit: String? = nil,
                        grade: PulseGrade? = nil, status: String? = nil) -> some View {
        let tint = grade.map(ink) ?? Color.primary
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: title).font(.system(size: 12)).foregroundStyle(.secondary)
                if let status {
                    Text(verbatim: status).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value)
                    .font(.system(size: grade == nil ? 16 : 19, weight: .semibold)).monospacedDigit()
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
        let enough = day.turns >= 5 && day.sessions >= 2 && day.historyTurns >= 10
        let hasContext = performance.model != nil && performance.effort != nil
        let hasComparison = performance.ready && hasContext && day.todayMedian != nil && day.historyMedian != nil
        let comparable = hasComparison && enough
        let grade = comparable ? day.grade : .neutral
        let status = if !performance.ready {
            "正在统计"
        } else if !hasContext {
            "等待模型信息"
        } else if !comparable {
            "样本不足"
        } else {
            grade.label("较快", "正常", "偏慢", "低速待确认")
        }
        let criteria = "至少需要今日 5 轮、2 个会话，过去 7 天 10 轮。"
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    sectionTitle("今日表现")
                    Text(verbatim: status)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(ink(grade))
                        .help("今日输出速度中位数比过去 7 天高至少 20% 为较快。低于过去 7 天的 80%，且最近 3 轮都低于该值，才判断为偏慢。")
                    Spacer(minLength: 4)
                    if hasComparison, let change = day.changePercent, change.isFinite {
                        let percent = change.formatted(.number.precision(.fractionLength(0...1))
                            .sign(strategy: .always(includingZero: false)))
                        Text(verbatim: "较过去 7 天 \(percent)%")
                            .font(.system(size: 12, weight: .medium)).monospacedDigit()
                            .foregroundStyle(ink(grade))
                            .help("今日输出速度中位数相对于过去 7 天的变化")
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.88)
                HStack {
                    Text(verbatim: modelDescription).lineLimit(1).truncationMode(.middle)
                        .help(modelDescription + "。仅统计相同模型、相同推理强度的记录。")
                    Spacer(minLength: 0)
                    Text("各项取中位数").fixedSize()
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                metric("今日输出", value: Self.medianReading(day.todayMedian), unit: "tok/s")
                metric("过去 7 天输出", value: Self.medianReading(day.historyMedian), unit: "tok/s")
                    .frame(width: 132)
                metric("今日首个 token 等待", value: Self.medianReading(day.firstTokenMedian), unit: "秒")
                    .help("今日从请求开始到收到第一个 token 的等待时间中位数")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("有效样本")
                    Text(verbatim: "今日 \(day.turns) 轮 · \(day.sessions) 个会话")
                    Spacer(minLength: 0)
                    Text(verbatim: "过去 7 天 \(day.historyTurns) 轮")
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                .accessibilityElement(children: .combine)
                if !enough { Text(verbatim: criteria) }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .help("只比较相同模型、相同推理强度的输出速度。" + criteria)
        }
    }

    private static func medianReading(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private var modelDescription: String {
        let effort = switch performance.effort?.lowercased() {
        case "none": "关闭"
        case "minimal": "最低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "超高"
        case "max": "最高"
        default: performance.effort ?? "未知"
        }
        return (performance.model ?? "模型未知") + " · 推理强度 " + effort
    }

    private func trendSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    sectionTitle("速度趋势")
                    if let time = snapshot.lastRateAt {
                        Text(verbatim: "更新于\(Self.relative(time, now: now))")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .help(Self.dateTime(time))
                    }
                }
                Spacer()
                Picker("速度指标", selection: Binding(get: { totalMode }, set: onSpeedChange)) {
                    Text("输出").tag(false)
                    Text("总消耗").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 112)
            }
            TrendView(samples: snapshot.history, totalMode: totalMode, now: now, lastRateAt: snapshot.lastRateAt)
        }
    }

    private func quotaSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("可用额度")
            if quotas.isEmpty {
                Text("暂无额度记录").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(quotas.sorted { $0.windowMinutes < $1.windowMinutes }, id: \.windowMinutes) { quota in
                    quotaRow(quota, now: now)
                }
            }
        }
    }

    private func quotaRow(_ quota: QuotaWindow, now: Date) -> some View {
        let expired = quota.isExpired(at: now)
        let remaining = max(0, min(100, 100 - quota.usedPercent))
        let value = remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        let reset = quota.resetsAt.map { Self.dateTime($0) + (expired ? " 已到重置时间" : " 重置") } ?? "重置时间未知"
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: Self.windowName(quota.windowMinutes))
                Spacer()
                if expired {
                    Text("旧记录").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text(verbatim: (expired ? "当时剩余 " : "剩余 ") + value)
                    .fontWeight(.medium).monospacedDigit()
            }
            .font(.system(size: 12))
            Text(verbatim: reset + " · 上报于" + Self.relative(quota.reportedAt, now: now))
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .help("上报时间 " + Self.dateTime(quota.reportedAt))
        }
        .accessibilityElement(children: .combine)
    }

    private var turnSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("本轮消耗")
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
                splitLabel("输入", value: snapshot.turnInput, color: inputColor)
                Spacer()
                splitLabel("输出", value: snapshot.turnOutput, color: outputColor)
            }
            .padding(.top, 6)
            VStack(spacing: 5) {
                detailRow("未缓存输入", count(snapshot.turnUncachedInput), unit: "tok",
                          help: "本轮输入 token 减去本轮命中缓存的输入 token")
                detailRow("首个 token 等待", latency, help: "Codex 在本轮结束时记录的首次 token 等待时间")
                detailRow("会话累计", count(snapshot.total), unit: "tok", help: "当前会话累计的 token")
                detailRow("上下文占用", context, help: "最近一次模型调用的 token 数占上下文窗口的比例")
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

    private var sectionDivider: some View { Divider().padding(.vertical, 11) }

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
        value?.formatted(.number.locale(Locale(identifier: "zh_CN"))) ?? "—"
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
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 1 { return "刚刚" }
        if seconds < 60 { return "\(seconds) 秒前" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86400) 天前"
    }

    private static func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day()
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private static func windowName(_ minutes: Int) -> String {
        if minutes == 10_080 { return "每周额度" }
        if minutes > 0, minutes.isMultiple(of: 1_440) { return "\(minutes / 1_440) 天额度" }
        if minutes > 0, minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时额度" }
        return "\(minutes) 分钟额度"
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
