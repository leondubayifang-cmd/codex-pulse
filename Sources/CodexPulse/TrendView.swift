import PulseCore
import SwiftUI

struct TrendView: View {
    let samples: [RateSample]
    let totalMode: Bool
    let now: Date
    let lastRateAt: Date?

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
        let ink: Color = totalMode ? .blue : .teal
        VStack(spacing: 4) {
            Canvas { context, size in
                let plot = CGRect(x: 2, y: 3, width: max(1, size.width - 4), height: max(1, size.height - 6))
                var guidelines = Path()
                for y in [plot.minY, plot.midY, plot.maxY] {
                    guidelines.move(to: CGPoint(x: plot.minX, y: y))
                    guidelines.addLine(to: CGPoint(x: plot.maxX, y: y))
                }
                context.stroke(guidelines, with: .color(.secondary.opacity(0.22)),
                               style: StrokeStyle(lineWidth: 0.65, dash: [2, 4]))
                let ceiling = max(1, peak ?? 0)
                var previous: Segment?
                var measured = Path()
                var points = Path()
                for interval in intervals {
                    let y = plot.maxY - plot.height * interval.rate / ceiling
                    let start = plot.minX + plot.width * interval.start / Self.span
                    let end = plot.minX + plot.width * interval.end / Self.span
                    if end - start < 1.25 {
                        points.addEllipse(in: CGRect(x: end - 1.6, y: y - 1.6, width: 3.2, height: 3.2))
                    } else {
                        if let previous, abs(previous.end - interval.start) < 0.001 {
                            let previousY = plot.maxY - plot.height * previous.rate / ceiling
                            measured.move(to: CGPoint(x: start, y: previousY))
                            measured.addLine(to: CGPoint(x: start, y: y))
                        }
                        measured.move(to: CGPoint(x: start, y: y))
                        measured.addLine(to: CGPoint(x: end, y: y))
                    }
                    previous = interval
                }
                context.stroke(measured, with: .color(ink),
                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                context.fill(points, with: .color(ink))
            }
            .frame(height: 48)
            .overlay {
                if intervals.isEmpty {
                    Text(verbatim: lastRateAt == nil
                         ? pulseText("等待速度采样", "Waiting for speed samples")
                         : pulseText("近两分钟没有速度采样", "No samples in the last two minutes"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            HStack {
                Text(pulseText("2 分钟前", "2 min ago"))
                Spacer()
                if let peak { Text(verbatim: pulseText("峰值 ", "Peak ") + Self.compact(peak) + " tok/s") }
                Spacer()
                Text(pulseText("现在", "Now"))
            }
            .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(pulseText("每段横线表示该采样区间的平均速度。超过 30 秒的采样空档留白。",
                        "Each segment shows the interval average. Gaps longer than 30 seconds stay blank."))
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
