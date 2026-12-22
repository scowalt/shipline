import Foundation
import ShiplineCore

public protocol ShipmentSource: Sendable {
    func shipments() async throws(ShiplineAPIError) -> ShipmentsResponse
    func add(_ request: AddShipmentRequest) async throws(ShiplineAPIError) -> TrackedShipment
    func deliveryPhoto(shipmentID: String) async throws(ShiplineAPIError) -> DeliveryPhoto
    func setDestination(shipmentID: String, _ destination: String?) async throws(ShiplineAPIError) -> TrackedShipment
    func setArchived(shipmentID: String, _ archived: Bool) async throws(ShiplineAPIError) -> TrackedShipment
    func attachTracking(shipmentID: String, carrier: Carrier, trackingNumber: TrackingNumber) async throws(ShiplineAPIError) -> TrackedShipment
}

extension ShipmentService: ShipmentSource {}

public struct DemoShipmentSource: ShipmentSource {
    public static let launchArgument = "-demo"

    public static let openArgument = "-open"

    public static var isActive: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

    public static var openedShipmentID: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard isActive, let index = arguments.firstIndex(of: openArgument), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    private static let readOnly = ShiplineAPIError.invalidRequest("Demo mode doesn't change deliveries.")

    public init() {}

    public func shipments() async throws(ShiplineAPIError) -> ShipmentsResponse {
        if HTTPTransport.isForcedOffline { throw .offline }
        return ShipmentsResponse(shipments: SampleShipments.all(now: .now))
    }

    public func add(_ request: AddShipmentRequest) async throws(ShiplineAPIError) -> TrackedShipment { throw Self.readOnly }
    public func deliveryPhoto(shipmentID: String) async throws(ShiplineAPIError) -> DeliveryPhoto { throw Self.readOnly }
    public func setDestination(shipmentID: String, _ destination: String?) async throws(ShiplineAPIError) -> TrackedShipment { throw Self.readOnly }
    public func setArchived(shipmentID: String, _ archived: Bool) async throws(ShiplineAPIError) -> TrackedShipment { throw Self.readOnly }
    public func attachTracking(shipmentID: String, carrier: Carrier, trackingNumber: TrackingNumber) async throws(ShiplineAPIError) -> TrackedShipment { throw Self.readOnly }
}
