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

    private struct Readback: Decodable {
        let known: LastKnownShipments
        let skipped: Int

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rows = try ShipmentsResponse(from: decoder)
            known = try LastKnownShipments(
                fetchedAt: container.decode(Date.self, forKey: .fetchedAt),
                shipments: rows.shipments,
                unreadable: container.decode(Int.self, forKey: .unreadable) + rows.unreadable
            )
            skipped = rows.unreadable
        }
    }

    public init(from decoder: any Decoder) throws {
        self = try Readback(from: decoder).known
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decode(_ data: Data, onSkippedRows: () -> Void = {}) throws -> LastKnownShipments {
        let readback = try JSONDecoder().decode(Readback.self, from: data)
        if readback.skipped > 0 { onSkippedRows() }
        return readback.known
    }
}
