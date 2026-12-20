import Foundation

public enum SampleShipments {
    public static let home = Place(
        id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
        name: "Home",
        address: PostalAddress(lines: ["600 Example St", "San Francisco, CA 94107"])
    )

    public static let coordinates: [String: Coordinate] = [
        "600 Example St, San Francisco, CA 94107": Coordinate(latitude: 37.7786, longitude: -122.3893),
        "San Francisco, CA": Coordinate(latitude: 37.7793, longitude: -122.4193),
        "Oakland, CA": Coordinate(latitude: 37.8044, longitude: -122.2712),
        "Sacramento, CA": Coordinate(latitude: 38.5816, longitude: -121.4944),
        "Salt Lake City, UT": Coordinate(latitude: 40.7608, longitude: -111.8910),
        "Louisville, KY": Coordinate(latitude: 38.2527, longitude: -85.7585),
        "Reno, NV": Coordinate(latitude: 39.5296, longitude: -119.8138),
    ]

    public static func all(now: Date, calendar: Calendar = .current) -> [TrackedShipment] {
        let hour: TimeInterval = 3_600
        let day: TimeInterval = 86_400
        let today = calendar.startOfDay(for: now)
        let nextHour = calendar.dateInterval(of: .hour, for: now)?.end ?? now
        func shipment(_ id: String, _ carrier: Carrier, _ number: String, label: String? = nil, items: [String] = [], estimate: DeliveryEstimate? = nil, events: [TrackingEvent], archived: Bool = false, pickup: PickupInfo? = nil) -> TrackedShipment {
            TrackedShipment(
                id: "demo_\(id)",
                shipment: Shipment(trackingNumber: TrackingNumber(number)!, carrier: carrier, label: label, estimate: estimate, events: events),
                updatedAt: now,
                destination: "Home",
                archivedAt: archived ? now - 2 * day : nil,
                pickup: pickup,
                items: items
            )
        }
        let readyAt = now - 3 * hour
        return [
            shipment("out_for_delivery", .amazon, "TBA000000000001", items: ["Anker USB-C charger, 65 W"],
                     estimate: .window(DateInterval(start: nextHour, end: nextHour + 3 * hour)),
                     events: [
                        TrackingEvent(occurredAt: now - 9 * day / 4, status: .inTransit, summary: "Shipped", location: "Sacramento, CA"),
                        TrackingEvent(occurredAt: now - 2 * hour, status: .outForDelivery, summary: "Out for delivery", location: "San Francisco, CA"),
                     ]),
            shipment("ready_for_pickup", .usps, "9400100000000000000001", label: "Library book return",
                     events: [TrackingEvent(occurredAt: readyAt, status: .readyForPickup(at: readyAt), summary: "Available for pickup", location: "San Francisco, CA 94107")],
                     pickup: PickupInfo(room: "Smart Package Room", location: "Lobby", pin: "482913", readyAt: readyAt)),
            shipment("in_transit", .ups, "1Z0000000000000001", label: "Running shoes",
                     estimate: .day(today + day),
                     events: [
                        TrackingEvent(occurredAt: now - 3 * day, status: .inTransit, summary: "Departed facility", location: "Louisville, KY"),
                        TrackingEvent(occurredAt: now - 2 * day, status: .inTransit, summary: "Arrived at facility", location: "Salt Lake City, UT"),
                        TrackingEvent(occurredAt: now - day, status: .inTransit, summary: "Arrived at facility", location: "Sacramento, CA"),
                        TrackingEvent(occurredAt: now - 6 * hour, status: .inTransit, summary: "Departed facility", location: "Oakland, CA"),
                     ]),
            shipment("pre_transit", .fedex, "000000000001", label: "Desk lamp",
                     estimate: .day(today + 4 * day),
                     events: [TrackingEvent(occurredAt: now - day, status: .preTransit, summary: "Label created")]),
            shipment("awaiting_carrier", .usps, "9400100000000000000002", label: "Etsy order", events: []),
            TrackedShipment(
                id: "demo_ordered_dated",
                shipment: Shipment(
                    tracking: .notYetShipped,
                    estimate: .day(today + 2 * day),
                    events: [TrackingEvent(occurredAt: now - 12 * hour, status: .ordered, summary: "Not yet shipped")]
                ),
                updatedAt: now,
                destination: "Home",
                items: ["Tallpine Tablet Floor Stand"],
                merchant: "Amazon"
            ),
            TrackedShipment(
                id: "demo_ordered",
                shipment: Shipment(
                    tracking: .notYetShipped,
                    events: [TrackingEvent(occurredAt: now - 16 * hour, status: .ordered, summary: "Order confirmed")]
                ),
                updatedAt: now,
                destination: "Home",
                orderID: "1000000001",
                items: ["Roland FP-10 Value Bundle Kit (Black)"],
                merchant: "B&H Photo",
                orderURL: URL(string: "https://www.bhphotovideo.com")
            ),
            shipment("attempt_failed", .fedex, "000000000002", label: "Monitor arm",
                     estimate: .day(today),
                     events: [TrackingEvent(occurredAt: now - 4 * hour, status: .attemptFailed(reason: "No one available to sign"), summary: "No one available to sign", location: "San Francisco, CA")]),
            shipment("exception", .ups, "1Z0000000000000002", label: "Coffee beans",
                     estimate: .day(today + 2 * day),
                     events: [TrackingEvent(occurredAt: now - 8 * hour, status: .exception(reason: "Weather delay"), summary: "Weather delay", location: "Reno, NV")]),
            shipment("delivered", .amazon, "TBA000000000002", items: ["Paper towels, 12 rolls"],
                     events: [TrackingEvent(occurredAt: now - 20 * hour, status: .delivered(at: now - 20 * hour), summary: "Delivered, front door", location: "San Francisco, CA")]),
            shipment("returned_to_sender", .usps, "9400100000000000000003", label: "Phone case",
                     events: [TrackingEvent(occurredAt: now - 3 * day, status: .returnedToSender, summary: "Returned to sender")]),
            shipment("archived", .ups, "1Z0000000000000003", label: "Headphones",
                     events: [TrackingEvent(occurredAt: now - 5 * day, status: .delivered(at: now - 5 * day), summary: "Delivered")],
                     archived: true),
        ]
    }
}
