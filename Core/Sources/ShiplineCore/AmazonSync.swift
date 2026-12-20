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

    public static func due(_ deliveries: [AmazonDelivery], existing: [TrackedShipment]) -> [AmazonDelivery] {
        let awaitingPhoto = Set(existing.filter { $0.carrier == .amazon && !$0.hasDeliveryPhoto }.flatMap(\.orderIDs))
        var seenURLs = Set<URL>()
        var seenPackages = Set<String>()
        let underway = deliveries.filter { $0.stage == .underway && seenURLs.insert($0.trackURL).inserted }
        let delivered = deliveries.filter { delivery in
            guard delivery.stage == .justDelivered, let order = delivery.orderID, awaitingPhoto.contains(order) else { return false }
            return seenPackages.insert(delivery.packageKey).inserted
        }
        return Array((underway + delivered).prefix(maxOrders))
    }

    public static func photoToFetch(for package: AmazonPackage, existing: [TrackedShipment]) -> URL? {
        guard let photo = package.deliveryPhoto, package.carrier == .amazon, let number = package.trackingNumber else { return nil }
        let known = existing.first { $0.carrier == .amazon && $0.trackingNumber == number }
        return known?.hasDeliveryPhoto == true ? nil : photo
    }

    public static func step(for package: AmazonPackage, delivery: AmazonDelivery, existing: [TrackedShipment], destination: String? = nil, photo: DeliveryPhoto? = nil, timeZone: TimeZone = .current) -> AmazonSyncStep {
        let items = delivery.titles.isEmpty || package.titlesAreListed && Set(package.titles).isStrictSuperset(of: delivery.titles) ? package.titles : delivery.titles
        let images = package.images.merging(delivery.images) { _, card in card }.filter { items.contains($0.key) }
        guard let number = package.trackingNumber, let carrier = package.carrier else {
            guard let orderID = delivery.orderID, !items.isEmpty else { return .notShippedYet }
            if let tracked = existing.first(where: { !$0.isNotYetShipped && $0.orderIDs.contains(orderID) }) {
                return .alreadyTracked(id: tracked.id)
            }
            if let pending = existing.first(where: { $0.isNotYetShipped && $0.orderIDs.contains(orderID) }) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = timeZone
                let sameEstimate: Bool = switch (pending.shipment.estimate?.day, package.estimate?.day) {
                case (_, nil): true
                case (let a?, let b?): calendar.isDate(a, inSameDayAs: b)
                case (nil, .some): false
                }
                let destinationSynced = destination == nil || pending.destination == destination || pending.destinationManual
                if Set(items).isSubset(of: pending.items),
                   images.allSatisfy({ pending.itemImages[$0.key] == $0.value }),
                   sameEstimate,
                   destinationSynced {
                    return .alreadyTracked(id: pending.id)
                }
            }
            return .add(AddShipmentRequest(
                label: AmazonOrders.label(for: items),
                merchant: "Amazon",
                orderID: orderID,
                destination: destination,
                estimate: package.estimate,
                items: items,
                itemImages: images,
                timeZone: timeZone
            ))
        }
        let request = AddShipmentRequest(carrier: carrier, trackingNumber: number, label: AmazonOrders.label(for: items), destination: destination, orderID: delivery.orderID, items: items, itemImages: images)
        let known = existing.first { $0.carrier == carrier && $0.trackingNumber == number }
        switch carrier {
        case .amazon:
            let update = DeviceUpdate(status: package.status, label: request.label, estimate: package.estimate, events: package.events, destination: destination, orderID: delivery.orderID, items: items, itemImages: images, deliveryPhoto: photo, timeZone: timeZone)
            return .report(id: known?.id, request, update)
        case _ where ShiplineAPI.trackedCarriers.contains(carrier):
            guard let known, Set(items).isSubset(of: known.items), delivery.orderID.map(known.orderIDs.contains) ?? true, images.allSatisfy({ known.itemImages[$0.key] == $0.value }) else { return .add(request) }
            guard let destination, known.destination != destination, !known.destinationManual else { return .alreadyTracked(id: known.id) }
            return .placeKnown(id: known.id, DeviceUpdate(status: .awaitingCarrier, estimate: nil, events: [], destination: destination, timeZone: timeZone))
        default:
            return .unsupported(carrier)
        }
    }
}
