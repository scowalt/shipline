import Foundation
import Observation
import ShiplineCore
import ShiplineKit
import WidgetKit

@Observable
final class ShipmentStore {
    enum Load {
        case loading
        case loaded
        case failed(ShiplineAPIError)
    }

    private(set) var shipments: [TrackedShipment] = [] {
        didSet { publishSnapshot() }
    }
    private(set) var unreadable = 0
    private(set) var load: Load = .loading
    private(set) var lastRefreshed: Date?
    private let service: any ShipmentSource
    private let refreshPolicy: RefreshPolicy
    private let now: () -> Date
    private var activeRefresh: Task<Void, Never>?
    @ObservationIgnored private var publishedDeliveries: [UpcomingDelivery]?

    init(
        service: any ShipmentSource = ShipmentService(),
        refreshPolicy: RefreshPolicy = .foreground,
        now: @escaping () -> Date = { .now }
    ) {
        self.service = service
        self.refreshPolicy = refreshPolicy
        self.now = now
    }

    static func launching(with arguments: [String]) -> ShipmentStore {
        arguments.contains(DemoShipmentSource.launchArgument) ? ShipmentStore(service: DemoShipmentSource()) : ShipmentStore()
    }

    var isStale: Bool { refreshPolicy.isStale(lastRefreshed: lastRefreshed, now: now()) }

    func refresh() async {
        if let activeRefresh {
            await activeRefresh.value
            return
        }
        let task = Task {
            defer { activeRefresh = nil }
            do throws(ShiplineAPIError) {
                let response = try await service.shipments()
                shipments = response.shipments
                unreadable = response.unreadable
                load = .loaded
                lastRefreshed = now()
            } catch {
                load = .failed(error)
            }
        }
        activeRefresh = task
        await task.value
    }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard isStale else { return false }
        await refresh()
        return true
    }

    func deliveryPhoto(for id: String) async throws(ShiplineAPIError) -> DeliveryPhoto {
        try await service.deliveryPhoto(shipmentID: id)
    }

    func setDestination(_ destination: String?, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setDestination(shipmentID: id, destination)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
    }

    func setArchived(_ archived: Bool, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setArchived(shipmentID: id, archived)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
    }

    @discardableResult
    func attachTracking(carrier: Carrier, trackingNumber: TrackingNumber, for id: String) async throws(ShiplineAPIError) -> TrackedShipment {
        let updated = try await service.attachTracking(shipmentID: id, carrier: carrier, trackingNumber: trackingNumber)
        if updated.id == id {
            if let index = shipments.firstIndex(where: { $0.id == id }) {
                shipments[index] = updated
            } else {
                shipments.insert(updated, at: 0)
            }
        } else {
            shipments.removeAll { $0.id == id }
            if let index = shipments.firstIndex(where: { $0.id == updated.id }) {
                shipments[index] = updated
            } else {
                shipments.insert(updated, at: 0)
            }
        }
        return updated
    }

    private func publishSnapshot() {
        let snapshot = DeliverySnapshot(shipments: shipments, writtenAt: now())
        guard snapshot.deliveries != publishedDeliveries, let store = SnapshotStore.shared, (try? store.save(snapshot)) != nil else { return }
        publishedDeliveries = snapshot.deliveries
        WidgetCenter.shared.reloadAllTimelines()
    }

    var active: [TrackedShipment] { shipments.filter { !$0.isArchived } }
    var archived: [TrackedShipment] { shipments.filter(\.isArchived) }

    func add(_ request: AddShipmentRequest) async throws(ShiplineAPIError) {
        let added = try await service.add(request)
        shipments.removeAll { $0.id == added.id }
        shipments.insert(added, at: 0)
    }
}
