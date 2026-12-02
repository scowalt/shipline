import Foundation

public enum AmazonSyncStep: Hashable, Sendable {
    case notShippedYet
    case unsupported(Carrier)
    case alreadyTracked(id: String)
    case placeKnown(id: String, DeviceUpdate)
    case add(AddShipmentRequest)
    case report(id: String?, AddShipmentRequest, DeviceUpdate)
}

public enum AmazonSync {
    public static let maxOrders = 10

    public static func active(_ deliveries: [AmazonDelivery]) -> [AmazonDelivery] {
        var seen = Set<URL>()
        return Array(deliveries.filter { $0.isActive && seen.insert($0.trackURL).inserted }.prefix(maxOrders))
    }

    public static func step(for package: AmazonPackage, delivery: AmazonDelivery, existing: [TrackedShipment], destination: String? = nil, timeZone: TimeZone = .current) -> AmazonSyncStep {
        guard let number = package.trackingNumber, let carrier = package.carrier else { return .notShippedYet }
        let items = delivery.titles.isEmpty ? package.titles : delivery.titles
        let request = AddShipmentRequest(carrier: carrier, trackingNumber: number, label: AmazonOrders.label(for: items), destination: destination, orderID: delivery.orderID, items: items, itemImages: delivery.images)
        let known = existing.first { $0.carrier == carrier && $0.trackingNumber == number }
        switch carrier {
        case .amazon:
            let update = DeviceUpdate(status: package.status, estimatedDelivery: package.expectedDelivery, events: package.events, destination: destination, orderID: delivery.orderID, items: items, itemImages: delivery.images, timeZone: timeZone)
            return .report(id: known?.id, request, update)
        case _ where ShiplineAPI.trackedCarriers.contains(carrier):
            guard let known, Set(items).isSubset(of: known.items), delivery.orderID.map(known.orderIDs.contains) ?? true, delivery.images.allSatisfy({ known.itemImages[$0.key] == $0.value }) else { return .add(request) }
            guard let destination, known.destination != destination, !known.destinationManual else { return .alreadyTracked(id: known.id) }
            return .placeKnown(id: known.id, DeviceUpdate(status: .awaitingCarrier, estimatedDelivery: nil, events: [], destination: destination, timeZone: timeZone))
        default:
            return .unsupported(carrier)
        }
    }
}
