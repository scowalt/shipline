import Foundation

public struct UpcomingDelivery: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var carrier: Carrier
    public var status: DeliveryStatus
    public var estimate: DeliveryEstimate?

    public init(_ shipment: TrackedShipment) {
        id = shipment.id
        title = shipment.title
        carrier = shipment.carrier
        status = shipment.status
        estimate = shipment.upcomingEstimate
    }

    public func arrival(now: Date, calendar: Calendar = .current) -> Arrival {
        Arrival(status: status, expected: estimate?.day, now: now, calendar: calendar)
    }
}

public struct DeliverySnapshot: Codable, Hashable, Sendable {
    public var writtenAt: Date
    public var deliveries: [UpcomingDelivery]

    public init(writtenAt: Date, deliveries: [UpcomingDelivery]) {
        self.writtenAt = writtenAt
        self.deliveries = deliveries
    }

    public init(shipments: [TrackedShipment], writtenAt: Date) {
        let upcoming = shipments.filter { !$0.isArchived && !$0.status.isTerminal }
        self.init(writtenAt: writtenAt, deliveries: DeliveryGroups.stableSorted(upcoming, by: DeliveryGroups.expectedOrder).map(UpcomingDelivery.init))
    }

    public var next: UpcomingDelivery? { deliveries.first }

    public func encoded() throws -> Data {
        try Self.encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> DeliverySnapshot {
        try decoder.decode(DeliverySnapshot.self, from: data)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

extension Arrival {
    public var phrase: String? {
        switch self {
        case .inDays(0): "Today"
        case .inDays(1): "Tomorrow"
        case .inDays(let days): "In \(days) days"
        case .readyForPickup: "Ready for pickup"
        case .delivered: "Delivered"
        case .overdue: "Late"
        case .unknown: nil
        }
    }
}
