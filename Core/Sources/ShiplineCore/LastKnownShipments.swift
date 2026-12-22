import Foundation

public struct LastKnownShipments: Codable, Hashable, Sendable {
    public var fetchedAt: Date
    public var shipments: [TrackedShipment]
    public var unreadable: Int

    enum CodingKeys: String, CodingKey {
        case fetchedAt, shipments, unreadable
    }

    public init(fetchedAt: Date, shipments: [TrackedShipment], unreadable: Int) {
        self.fetchedAt = fetchedAt
        self.shipments = shipments
        self.unreadable = unreadable
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try ShipmentsResponse(from: decoder)
        fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        shipments = rows.shipments
        unreadable = try container.decode(Int.self, forKey: .unreadable) + rows.unreadable
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decode(_ data: Data) throws -> LastKnownShipments {
        try JSONDecoder().decode(LastKnownShipments.self, from: data)
    }
}
