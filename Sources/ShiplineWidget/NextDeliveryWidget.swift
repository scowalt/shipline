import SwiftUI
import WidgetKit

struct NextDeliveryEntry: TimelineEntry {
    let date: Date
}

struct NextDeliveryProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextDeliveryEntry {
        NextDeliveryEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (NextDeliveryEntry) -> Void) {
        completion(NextDeliveryEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextDeliveryEntry>) -> Void) {
        completion(Timeline(entries: [NextDeliveryEntry(date: .now)], policy: .never))
    }
}

struct NextDeliveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextDelivery", provider: NextDeliveryProvider()) { _ in
            Label("No deliveries", systemImage: "shippingbox")
                .font(.caption)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Next Delivery")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}
