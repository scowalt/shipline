import Foundation

public struct TrackedShipment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var shipment: Shipment
    public var updatedAt: Date
    public var lastError: String?
    public var destination: String?
    public var destinationCity: String?
    public var destinationManual: Bool
    public var archivedAt: Date?
    public var orderID: String?
    public var orderIDs: [String]
    public var pickup: PickupInfo?
    public var items: [String]
    public var itemImages: [String: URL]
    public var hasDeliveryPhoto: Bool
    public var merchant: String?
    public var orderURL: URL?

    public var carrier: Carrier? { shipment.carrier }
    public var trackingNumber: TrackingNumber? { shipment.trackingNumber }
    public var isNotYetShipped: Bool { shipment.isNotYetShipped }
    public var sourceDisplayName: String? { carrier?.displayName ?? merchant }
    public var label: String? { shipment.label }
    public var status: DeliveryStatus { shipment.status }
    public var latestEvent: TrackingEvent? { shipment.timeline.first }
    public var isArchived: Bool { archivedAt != nil }
    public var title: String {
        AmazonOrders.label(for: items)
            ?? label
            ?? carrier.flatMap { c in trackingNumber.map { "\(c.displayName) \($0)" } }
            ?? merchant
            ?? orderID.map { "Order \($0)" }
            ?? "Order"
    }

    public init(id: String, shipment: Shipment, updatedAt: Date, lastError: String? = nil, destination: String? = nil, destinationCity: String? = nil, destinationManual: Bool = false, archivedAt: Date? = nil, orderID: String? = nil, orderIDs: [String] = [], pickup: PickupInfo? = nil, items: [String] = [], itemImages: [String: URL] = [:], hasDeliveryPhoto: Bool = false, merchant: String? = nil, orderURL: URL? = nil) {
        self.id = id
        self.shipment = shipment
        self.updatedAt = updatedAt
        self.lastError = lastError
        self.destination = destination
        self.destinationCity = destinationCity
        self.destinationManual = destinationManual
        self.archivedAt = archivedAt
        self.orderID = orderID
        self.orderIDs = orderIDs.isEmpty ? orderID.map { [$0] } ?? [] : orderIDs
        self.pickup = pickup
        self.items = items
        self.itemImages = itemImages
        self.hasDeliveryPhoto = hasDeliveryPhoto
        self.merchant = merchant
        self.orderURL = orderURL
    }

    enum CodingKeys: String, CodingKey {
        case id, carrier, label, events, pickup, items, merchant
        case itemImages = "item_images"
        case hasDeliveryPhoto = "has_delivery_photo"
        case trackingNumber = "tracking_number"
        case updatedAt = "updated_at"
        case lastError = "last_error"
        case destination
        case destinationCity = "destination_city"
        case destinationManual = "destination_manual"
        case estimatedDelivery = "estimated_delivery"
        case estimatedWindow = "estimated_window"
        case archivedAt = "archived_at"
        case orderID = "order_id"
        case orderIDs = "order_ids"
        case orderURL = "order_url"
    }

    private static func estimate(in container: KeyedDecodingContainer<CodingKeys>) throws -> DeliveryEstimate? {
        if let window = try? container.decodeIfPresent(WireWindow.self, forKey: .estimatedWindow), let interval = window.interval {
            return .window(interval)
        }
        return try container.decodeIfPresent(String.self, forKey: .estimatedDelivery).flatMap(WireDate.day).map(DeliveryEstimate.day)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let events = try container.decode([WireEvent].self, forKey: .events)
        id = try container.decode(String.self, forKey: .id)
        updatedAt = try WireDate.decode(container.decode(String.self, forKey: .updatedAt), at: container.codingPath)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        destination = try container.decodeIfPresent(String.self, forKey: .destination)
        destinationCity = try container.decodeIfPresent(String.self, forKey: .destinationCity)
        destinationManual = try container.decodeIfPresent(Bool.self, forKey: .destinationManual) ?? false
        orderID = try container.decodeIfPresent(String.self, forKey: .orderID)
        let listed = (try? container.decodeIfPresent([String].self, forKey: .orderIDs)) ?? []
        orderIDs = listed.isEmpty ? orderID.map { [$0] } ?? [] : listed
        items = try container.decodeIfPresent([String].self, forKey: .items) ?? []
        itemImages = ((try? container.decodeIfPresent([String: String].self, forKey: .itemImages)) ?? [:]).compactMapValues(URL.init(string:))
        hasDeliveryPhoto = try container.decodeIfPresent(Bool.self, forKey: .hasDeliveryPhoto) ?? false
        pickup = try container.decodeIfPresent(WirePickup.self, forKey: .pickup)?.pickup
        archivedAt = try container.decodeIfPresent(String.self, forKey: .archivedAt).map { try WireDate.decode($0, at: container.codingPath) }
        merchant = try container.decodeIfPresent(String.self, forKey: .merchant)
        orderURL = try container.decodeIfPresent(String.self, forKey: .orderURL)
            .flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" && $0.host()?.isEmpty == false ? $0 : nil }
        let carrier = try container.decodeIfPresent(Carrier.self, forKey: .carrier)
        let trackingNumber = try container.decodeIfPresent(TrackingNumber.self, forKey: .trackingNumber)
        let tracking: ShipmentTracking
        switch (carrier, trackingNumber) {
        case (let carrier?, let trackingNumber?):
            tracking = .carrier(carrier, trackingNumber)
        case (nil, nil):
            tracking = .notYetShipped
        case (.some, nil), (nil, .some):
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "carrier and tracking_number must both be present or both be null"))
        }
        shipment = Shipment(
            tracking: tracking,
            label: try container.decodeIfPresent(String.self, forKey: .label),
            estimate: try Self.estimate(in: container),
            events: events.compactMap(\.event)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(carrier, forKey: .carrier)
        try container.encodeIfPresent(trackingNumber, forKey: .trackingNumber)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encode(shipment.events.compactMap { WireEventBody($0, occurredAt: WireDate.encode($0.occurredAt)) }, forKey: .events)
        switch shipment.estimate {
        case .day(let date): try container.encode(WireDate.encodeDay(date), forKey: .estimatedDelivery)
        case .window(let interval): try container.encode(WireWindow(interval), forKey: .estimatedWindow)
        case nil: break
        }
        try container.encode(WireDate.encode(updatedAt), forKey: .updatedAt)
        try container.encodeIfPresent(lastError, forKey: .lastError)
        try container.encodeIfPresent(destination, forKey: .destination)
        try container.encodeIfPresent(destinationCity, forKey: .destinationCity)
        try container.encode(destinationManual, forKey: .destinationManual)
        try container.encodeIfPresent(archivedAt.map(WireDate.encode), forKey: .archivedAt)
        try container.encodeIfPresent(orderID, forKey: .orderID)
        try container.encode(orderIDs, forKey: .orderIDs)
        try container.encodeIfPresent(pickup.map(WirePickup.init), forKey: .pickup)
        try container.encode(items, forKey: .items)
        try container.encode(itemImages.mapValues(\.absoluteString), forKey: .itemImages)
        try container.encode(hasDeliveryPhoto, forKey: .hasDeliveryPhoto)
        try container.encodeIfPresent(merchant, forKey: .merchant)
        try container.encodeIfPresent(orderURL?.absoluteString, forKey: .orderURL)
    }
}

public struct ShipmentsResponse: Decodable, Hashable, Sendable {
    public var shipments: [TrackedShipment]
    public var unreadable: Int

    enum CodingKeys: String, CodingKey {
        case shipments
    }

    public init(shipments: [TrackedShipment], unreadable: Int = 0) {
        self.shipments = shipments
        self.unreadable = unreadable
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try container.decode([Readable].self, forKey: .shipments)
        shipments = rows.compactMap(\.shipment)
        unreadable = rows.count - shipments.count
    }

    public static func unreadableNotice(_ count: Int) -> String {
        count == 1 ? "1 shipment couldn't be read" : "\(count) shipments couldn't be read"
    }

    private struct Readable: Decodable {
        var shipment: TrackedShipment?

        init(from decoder: any Decoder) throws {
            shipment = try? TrackedShipment(from: decoder)
        }
    }
}

private struct WireWindow: Codable {
    var start: String
    var end: String

    init(_ interval: DateInterval) {
        start = WireDate.encode(interval.start)
        end = WireDate.encode(interval.end)
    }

    var interval: DateInterval? {
        guard let start = try? WireDate.decode(start, at: []), let end = try? WireDate.decode(end, at: []), start < end else { return nil }
        return DateInterval(start: start, end: end)
    }
}

private struct WirePickup: Codable {
    var pickup: PickupInfo

    init(_ pickup: PickupInfo) {
        self.pickup = pickup
    }

    enum CodingKeys: String, CodingKey {
        case room, location, pin
        case readyAt = "ready_at"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let readyAt = try WireDate.decode(container.decode(String.self, forKey: .readyAt), at: container.codingPath)
        pickup = PickupInfo(
            room: try container.decode(String.self, forKey: .room),
            location: try container.decodeIfPresent(String.self, forKey: .location),
            pin: try container.decodeIfPresent(String.self, forKey: .pin),
            readyAt: readyAt
        )
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pickup.room, forKey: .room)
        try container.encodeIfPresent(pickup.location, forKey: .location)
        try container.encodeIfPresent(pickup.pin, forKey: .pin)
        try container.encode(WireDate.encode(pickup.readyAt), forKey: .readyAt)
    }
}

private struct WireEvent: Decodable {
    var event: TrackingEvent?

    enum CodingKeys: String, CodingKey {
        case status, summary, location
        case occurredAt = "occurred_at"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let occurredAt = try WireDate.decode(container.decode(String.self, forKey: .occurredAt), at: container.codingPath)
        let summary = try container.decode(String.self, forKey: .summary)
        let name = try container.decode(String.self, forKey: .status)
        event = try WireStatus(rawValue: name).map { wire in
            TrackingEvent(occurredAt: occurredAt, status: wire.status(at: occurredAt, summary: summary), summary: summary, location: try container.decodeIfPresent(String.self, forKey: .location))
        }
    }
}

enum WireDate {
    static let carrierTimeZone = TimeZone(identifier: "America/New_York")!

    private static let easternLocalTime = Date.ISO8601FormatStyle(timeZone: carrierTimeZone)
        .year().month().day().dateTimeSeparator(.standard).time(includingFractionalSeconds: false)

    private static var localDay: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    }

    static func day(_ text: String) -> Date? {
        try? Date(text, strategy: localDay)
    }

    static func encodeDay(_ date: Date) -> String {
        date.formatted(localDay)
    }

    static func encode(_ date: Date) -> String {
        let roundedToTheMillisecond = date.addingTimeInterval(0.0005)
        return roundedToTheMillisecond.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func decode(_ text: String, at path: [any CodingKey]) throws -> Date {
        if let date = try? Date(text, strategy: .iso8601) { return date }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        if let date = try? Date(text, strategy: easternLocalTime) { return date }
        throw DecodingError.dataCorrupted(.init(codingPath: path, debugDescription: "Not an ISO 8601 date: \(text)"))
    }
}

extension TrackedShipment {
    public func matches(search query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        let fields = items + orderIDs + [title, trackingNumber?.description, carrier?.displayName, merchant, orderID, destination, destinationCity].compactMap(\.self)
        return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
    }
}
