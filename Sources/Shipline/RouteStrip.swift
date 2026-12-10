import ShiplineCore
import SwiftUI

struct RouteStrip: View {
    let route: Route

    private static let shownStops = 5

    private var shown: [RouteStop] { Array(route.stops.suffix(Self.shownStops)) }
    private var hidden: Int { route.stops.count - shown.count }
    private var pending: StopPlace? { route.hasArrived ? nil : route.destination }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)
                    .accessibilityLabel("\(hidden) earlier stops")
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { index, stop in
                column(stop, isCurrent: index == shown.count - 1)
            }
            if let pending {
                VStack(alignment: .trailing, spacing: 3) {
                    Image(systemName: pending.symbol).font(.system(size: 12))
                    Text(pending.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
                .frame(maxWidth: 64, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Going to \(pending.title)")
            }
        }
    }

    private func column(_ stop: RouteStop, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                marker(stop, isCurrent: isCurrent)
                if !isCurrent {
                    Capsule().fill(.blue).frame(height: 2.5)
                } else if pending != nil {
                    DashedLine().stroke(.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [3, 4]))
                        .frame(height: 2.5)
                }
            }
            .frame(height: 12)
            Text(stop.place.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isCurrent ? Color.orange : Color.primary)
                .lineLimit(1)
                .padding(.top, 5)
            Text(stop.firstScan, format: .dateTime.month(.abbreviated).day())
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func marker(_ stop: RouteStop, isCurrent: Bool) -> some View {
        if case .place = stop.place {
            Image(systemName: stop.place.symbol).font(.system(size: 12)).foregroundStyle(isCurrent ? .orange : .primary)
        } else if isCurrent {
            Circle().fill(.orange).frame(width: 10, height: 10)
        } else {
            Circle().stroke(.blue, lineWidth: 2.5).frame(width: 10, height: 10)
        }
    }
}

nonisolated private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
