import PulseCore
import SwiftUI

struct TrendView: View {
    let samples: [RateSample]
    let totalMode: Bool
    let now: Date
    let lastRateAt: Date?
    var compact = false
    var live = false

    private static let span: TimeInterval = 120

    private struct Segment {
        let start: Double
        let end: Double
        let rate: Double
    }

    private var segments: [Segment] {
        let origin = now.addingTimeInterval(-Self.span)
        return samples.compactMap { sample in
            let end = sample.end.timeIntervalSince(origin)
            let start = sample.start.timeIntervalSince(origin)
            let rate = totalMode ? sample.totalRate : sample.outputRate
            guard end >= 0, end <= Self.span, end > start, end - start <= 30,
                  rate.isFinite, rate >= 0 else { return nil }
            return Segment(start: max(0, start), end: end, rate: rate)
        }
    }

    var body: some View {
        let intervals = segments
        let peak = intervals.map(\.rate).max()
        let ink: Color = totalMode ? .teal : .accentColor
        VStack(spacing: 5) {
            Canvas { context, size in
                guard !intervals.isEmpty else { return }
                let plot = CGRect(x: 3, y: 4, width: max(1, size.width - 6), height: max(1, size.height - 8))
                var guide = Path()
                for y in [plot.midY, plot.maxY] {
                    guide.move(to: CGPoint(x: plot.minX, y: y))
                    guide.addLine(to: CGPoint(x: plot.maxX, y: y))
                }
                context.stroke(guide, with: .color(.secondary.opacity(0.19)),
                               style: StrokeStyle(lineWidth: 0.65, dash: [2, 4]))
                let ceiling = max(1, peak ?? 0)
                var line = Path()
                var area = Path()
                var runStart = plot.minX
                var previous: Segment?
                var lastPoint = CGPoint.zero
                func closeRun() {
                    area.addLine(to: CGPoint(x: lastPoint.x, y: plot.maxY))
                    area.addLine(to: CGPoint(x: runStart, y: plot.maxY))
                    area.closeSubpath()
                }
                // A new run starts after any gap. Connect only adjacent observed intervals.
                for interval in intervals {
                    let y = plot.maxY - plot.height * interval.rate / ceiling
                    let point = CGPoint(x: plot.minX + plot.width * interval.end / Self.span, y: y)
                    if let previous, abs(previous.end - interval.start) < 0.001 {
                        let mid = (lastPoint.x + point.x) / 2
                        let a = CGPoint(x: mid, y: lastPoint.y)
                        let b = CGPoint(x: mid, y: point.y)
                        line.addCurve(to: point, control1: a, control2: b)
                        area.addCurve(to: point, control1: a, control2: b)
                    } else {
                        if previous != nil { closeRun() }
                        runStart = plot.minX + plot.width * interval.start / Self.span
                        let start = CGPoint(x: runStart, y: y)
                        line.move(to: start)
                        area.move(to: start)
                        line.addLine(to: point)
                        area.addLine(to: point)
                    }
                    previous = interval
                    lastPoint = point
                }
                guard previous != nil else { return }
                closeRun()
                let wash = Gradient(colors: [ink.opacity(0.16), ink.opacity(0.01)])
                context.fill(area, with: .linearGradient(wash, startPoint: .zero, endPoint: CGPoint(x: 0, y: plot.maxY)))
                context.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                if live {
                    context.fill(Path(ellipseIn: CGRect(x: lastPoint.x - 2.6, y: lastPoint.y - 2.6,
                                                       width: 5.2, height: 5.2)), with: .color(ink))
                }
            }
            .frame(height: compact ? 54 : 60)
            .overlay {
                if intervals.isEmpty {
                    Text(verbatim: lastRateAt == nil
                         ? pulseText("等待速度采样", "Waiting for speed samples")
                         : pulseText("近两分钟没有速度采样", "No samples in the last two minutes"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ZStack {
                HStack {
                    Text(pulseText("2 分钟前", "2 min ago"))
                    Spacer()
                    Text(pulseText("现在", "Now"))
                }
                if !compact, let peak {
                    Text(verbatim: pulseText("峰值 ", "Peak ") + Self.compact(peak) + " tok/s")
                        .padding(.horizontal, 62).lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            .opacity(intervals.isEmpty ? 0 : 1)
            .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(pulseText("按各采样区间的平均速度绘制。超过 30 秒的采样空档留白。",
                        "The chart connects interval averages. Gaps longer than 30 seconds stay blank."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(totalMode
                            ? pulseText("最近两分钟总消耗速度", "Total token rate over the last two minutes")
                            : pulseText("最近两分钟输出速度", "Output rate over the last two minutes"))
        .accessibilityValue(peak.map {
            pulseText("共 \(intervals.count) 个样本，最高每秒 \(Self.compact($0)) token",
                      "Samples collected \(intervals.count), peak \(Self.compact($0)) tokens per second")
        } ?? pulseText("暂无速度采样", "No speed samples"))
    }

    private static func compact(_ value: Double) -> String {
        if value >= 1_000_000 {
            return (value / 1_000_000).formatted(.number.precision(.fractionLength(0...1))) + "M"
        }
        if value >= 1_000 {
            return (value / 1_000).formatted(.number.precision(.fractionLength(0...1))) + "K"
        }
        return value.formatted(.number.precision(.fractionLength(0...1)))
    }
}
