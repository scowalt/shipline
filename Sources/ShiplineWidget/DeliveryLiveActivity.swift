import ActivityKit
import ShiplineCore
import ShiplineKit
import SwiftUI
import WidgetKit

struct DeliveryLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DeliveryActivityAttributes.self) { context in
            LockScreenDay(day: context.state)
                .activityBackgroundTint(Color(red: 36 / 255, green: 36 / 255, blue: 40 / 255).opacity(0.72))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let day = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ExpandedHeadline(day: day)
                        .padding(.leading, 6)
                        .dynamicIsland(verticalPlacement: .belowIfTooWide)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(day.deliveredText)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedRows(day: day)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    HeroSymbol(hero: day.hero, size: 15)
                    if case .out(let count) = day.hero {
                        Text(count, format: .number).font(.count(14)).foregroundStyle(.orange)
                    }
                }
            } compactTrailing: {
                if let badge = day.compactTrailing(calendar: .current) {
                    Text(badge.text)
                        .font(.system(size: 12, weight: badge.tone == .quiet ? .semibold : .bold, design: badge.tone == .quiet ? .default : .rounded))
                        .foregroundStyle(badge.tone.color(quiet: .white.opacity(0.62)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } minimal: {
                switch day.hero {
                case .out(let count): Text(count, format: .number).font(.count(17)).foregroundStyle(.orange)
                case .allDelivered, .stopped: HeroSymbol(hero: day.hero, size: 17)
                }
            }
            .keylineTint(.orange)
        }
    }
}

private extension Font {
    static func count(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
}

private extension DeliveryDay.Tone {
    func color(quiet: Color = .white) -> Color {
        switch self {
        case .out: .orange
        case .quiet: quiet
        case .done: .green
        case .problem: .red
        }
    }
}

private struct HeroSymbol: View {
    let hero: DeliveryDay.Hero
    let size: CGFloat

    var body: some View {
        switch hero {
        case .out: Image(systemName: "truck.box.fill").font(.system(size: size)).foregroundStyle(.orange)
        case .allDelivered: Image(systemName: "checkmark.circle.fill").font(.system(size: size)).foregroundStyle(.green)
        case .stopped: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size)).foregroundStyle(.red)
        }
    }
}

private struct LockScreenDay: View {
    let day: DeliveryDay

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                switch day.hero {
                case .out(let count):
                    Text(count, format: .number).font(.count(40)).foregroundStyle(.orange)
                    Text("today").font(.caption.weight(.semibold)).opacity(0.85)
                case .allDelivered, .stopped:
                    HeroSymbol(hero: day.hero, size: 34)
                }
            }
            .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(day.lines(calendar: .current)) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: line.symbol).foregroundStyle(line.tone.color())
                        Text(line.detail.text).fontWeight(.semibold).foregroundStyle(line.detail.tone.color()).fixedSize()
                        Text(line.title).lineLimit(1).foregroundStyle(.white.opacity(line.isSettled ? 0.62 : 1))
                    }
                }
                .font(.system(size: 13))
                if let more = day.moreText {
                    Text(more).font(.caption).foregroundStyle(.white.opacity(0.62))
                }
                if let footer = day.footer(calendar: .current) {
                    Text(footer).font(.caption).foregroundStyle(.white.opacity(0.42)).lineLimit(1).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}

private struct ExpandedHeadline: View {
    let day: DeliveryDay

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch day.hero {
            case .out(let count):
                Text(count, format: .number).font(.count(28)).foregroundStyle(.orange)
                Text("arriving today").font(.caption.weight(.semibold))
            case .allDelivered:
                HeroSymbol(hero: day.hero, size: 22)
                Text("all delivered").font(.caption.weight(.semibold))
            case .stopped:
                HeroSymbol(hero: day.hero, size: 22)
                Text("not delivered").font(.caption.weight(.semibold))
            }
        }
        .lineLimit(1)
    }
}

private struct ExpandedRows: View {
    let day: DeliveryDay

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 5, verticalSpacing: 2) {
                ForEach(day.lines(calendar: .current)) { line in
                    GridRow {
                        Text(line.detail.text)
                            .fontWeight(.semibold)
                            .foregroundStyle(line.detail.tone.color())
                            .fixedSize()
                            .frame(minWidth: 82, alignment: .leading)
                        Text(line.title).lineLimit(1).foregroundStyle(.white.opacity(line.isSettled ? 0.62 : 1))
                    }
                }
            }
            .font(.system(size: 12))
            if let more = day.moreText {
                Text(more).font(.caption).foregroundStyle(.white.opacity(0.62))
            }
            if let footer = day.footer(calendar: .current) {
                Text(footer).font(.caption).foregroundStyle(.white.opacity(0.42)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
