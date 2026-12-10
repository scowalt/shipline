import ShiplineCore
import ShiplineKit
import SwiftUI
import WidgetKit

struct NextDeliveryEntry: TimelineEntry {
    let date: Date
    let snapshot: DeliverySnapshot?
}

struct NextDeliveryProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextDeliveryEntry {
        NextDeliveryEntry(date: .now, snapshot: DeliverySnapshot(shipments: SampleShipments.all(now: .now), writtenAt: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextDeliveryEntry) -> Void) {
        let entry = currentEntry()
        completion(entry.snapshot == nil && context.isPreview ? placeholder(in: context) : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextDeliveryEntry>) -> Void) {
        let entry = currentEntry()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: entry.date)) ?? entry.date.addingTimeInterval(86_400)
        completion(Timeline(entries: [entry], policy: .after(tomorrow)))
    }

    private func currentEntry() -> NextDeliveryEntry {
        NextDeliveryEntry(date: .now, snapshot: SnapshotStore.shared?.latest())
    }
}

struct NextDeliveryView: View {
    let entry: NextDeliveryEntry

    var body: some View {
        if let snapshot = entry.snapshot, let next = snapshot.next {
            VStack(alignment: .leading, spacing: 2) {
                Label(next.title, systemImage: next.status.symbol)
                    .lineLimit(2)
                Text([next.arrival(now: entry.date).phrase ?? next.status.title, next.carrier.displayName].joined(separator: " · "))
                    .foregroundStyle(.secondary)
                if snapshot.deliveries.count > 1 {
                    Text("+\(snapshot.deliveries.count - 1) more")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        } else {
            Label("No deliveries", systemImage: "shippingbox")
                .font(.caption)
        }
    }
}

struct NextDeliveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextDelivery", provider: NextDeliveryProvider()) { entry in
            NextDeliveryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Next Delivery")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}
