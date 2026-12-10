import ShiplineCore
import ShiplineKit
import SwiftUI
import WidgetKit

struct NextDeliveryEntry: TimelineEntry {
    let date: Date
    let snapshot: DeliverySnapshot?

    var board: DeliveryBoard {
        DeliveryBoard(snapshot ?? DeliverySnapshot(writtenAt: date, deliveries: []), now: date)
    }
}

struct NextDeliveryProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextDeliveryEntry {
        NextDeliveryEntry(date: .now, snapshot: DeliverySnapshot(shipments: SampleShipments.all(now: .now), writtenAt: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextDeliveryEntry) -> Void) {
        let snapshot = SnapshotStore.shared?.latest()
        completion(snapshot == nil && context.isPreview ? placeholder(in: context) : NextDeliveryEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextDeliveryEntry>) -> Void) {
        let now = Date.now
        let snapshot = SnapshotStore.shared?.latest()
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let windowEnds = (snapshot?.deliveries ?? []).compactMap { delivery -> Date? in
            guard case .window(let interval) = delivery.estimate, interval.end > now, interval.end < midnight else { return nil }
            return interval.end
        }
        let dates = [now] + Set(windowEnds).sorted() + [midnight]
        completion(Timeline(entries: dates.map { NextDeliveryEntry(date: $0, snapshot: snapshot) }, policy: .atEnd))
    }
}

struct NextDeliveryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NextDeliveryEntry

    var body: some View {
        let board = entry.board
        switch family {
        case .accessoryInline: Label(board.inlineText, systemImage: "shippingbox")
        case _ where board.isEmpty: NothingOnTheWay(family: family)
        case .systemMedium: BoardColumns(board: board)
        case .accessoryRectangular: LockScreenBoard(board: board)
        default: SmallBoard(board: board)
        }
    }
}

struct NextDeliveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextDelivery", provider: NextDeliveryProvider()) { entry in
            NextDeliveryView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Deliveries")
        .description("What arrives today, what waits for pickup and what comes later.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}
