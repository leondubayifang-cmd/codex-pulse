import PulseCore
import SwiftUI

enum MenuCard: String {
    case speed, usage, cache, today, quota
}

/// Opaque fills keep the contrast independent of the desktop behind the popover.
private struct CardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let paper = scheme == .dark ? Color(red: 0.165, green: 0.165, blue: 0.18) : Color.white
        content
            .background(paper, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.secondary, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func cardSurface() -> some View { modifier(CardSurface()) }
}

/// Only the disclosure owns the click. Segmented controls remain independent siblings.
struct CardToggle<Label: View>: View {
    let card: MenuCard
    @Binding var selection: MenuCard?
    @ViewBuilder let label: Label

    var body: some View {
        let open = card == selection
        Button {
            selection = open ? nil : card
        } label: {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? pulseText("已展开", "Expanded") : pulseText("已收起", "Collapsed"))
        .accessibilityHint(open ? pulseText("收起明细", "Hide details") : pulseText("展开明细", "Show details"))
    }
}

struct CardTitle: View {
    let title: String
    let open: Bool
    var caption: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let caption {
                Text(verbatim: caption).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Image(systemName: open ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .lineLimit(1).minimumScaleFactor(0.85)
    }
}

struct CardNumber: View {
    let text: String
    var unit: String? = nil
    var size: CGFloat = 23
    var ink = Color.primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: text)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(ink)
            if let unit, text != "—" {
                Text(verbatim: unit).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
    }
}
