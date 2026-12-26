import Foundation
import Observation
import ShiplineCore
import ShiplineKit
import WidgetKit

enum PushRefresh {
    case changed
    case unchanged
    case failed
}

@Observable
final class ShipmentStore {
    private(set) var shipments: [TrackedShipment] = []
    private(set) var unreadable = 0
    private(set) var state: DeliveryListState = .loading
    private var refreshedSinceLaunch = false
    private let service: any ShipmentSource
    private let cache: ShipmentCache
    private let photos: DeliveryPhotoCache?
    private let refreshPolicy: RefreshPolicy
    private let now: () -> Date
    private enum RefreshOwner { case app, scheduler }
    @ObservationIgnored private var activeRefresh: (task: Task<Void, Never>, owner: RefreshOwner)?
    @ObservationIgnored private var publishedDeliveries: [UpcomingDelivery]?

    init(
        service: any ShipmentSource = ShipmentService(),
        cache: ShipmentCache = .onDevice(),
        photos: DeliveryPhotoCache? = .onDevice(),
        refreshPolicy: RefreshPolicy = .foreground,
        now: @escaping () -> Date = { .now }
    ) {
        self.service = service
        self.cache = cache
        self.photos = photos
        self.refreshPolicy = refreshPolicy
        self.now = now
        if let known = cache.load() {
            shipments = known.shipments
            unreadable = known.unreadable
            state = .known(asOf: known.fetchedAt, failure: nil)
        }
    }

    static func launching(with arguments: [String]) -> ShipmentStore {
        let store = arguments.contains(DemoShipmentSource.launchArgument)
            ? ShipmentStore(service: DemoShipmentSource(), cache: .onDevice(demo: true), photos: nil)
            : ShipmentStore()
        store.refreshWhenConnectionReturns()
        return store
    }

    var isStale: Bool { refreshPolicy.isStale(lastRefreshed: refreshedSinceLaunch ? state.asOf : nil, now: now()) }

    func refresh() async {
        if let task = activeRefresh?.task {
            activeRefresh?.owner = .app
            await task.value
            return
        }
        await startRefresh(owner: .app).value
    }

    func refreshInBackground() async {
        guard !Task.isCancelled else { return }
        if let activeRefresh {
            await activeRefresh.task.value
            return
        }
        let task = startRefresh(owner: .scheduler)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                if activeRefresh?.owner == .scheduler, activeRefresh?.task == task { task.cancel() }
            }
        }
    }

    private func startRefresh(owner: RefreshOwner) -> Task<Void, Never> {
        let task = Task {
            defer { activeRefresh = nil }
            do throws(ShiplineAPIError) {
                let response = try await service.shipments()
                guard !Task.isCancelled else { return }
                shipments = response.shipments
                unreadable = response.unreadable
                state = state.refreshed(at: now())
                refreshedSinceLaunch = true
                keepChanges()
            } catch {
                if !Task.isCancelled { state = state.failed(error) }
            }
        }
        activeRefresh = (task, owner)
        return task
    }

    func refreshAfterPush() async -> PushRefresh {
        let known = (shipments, unreadable)
        await activeRefresh?.task.value
        await refresh()
        if state.failure != nil { return .failed }
        return known == (shipments, unreadable) ? .unchanged : .changed
    }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard isStale else { return false }
        await refresh()
        return true
    }

    func deliveryPhoto(for id: String) async throws(ShiplineAPIError) -> DeliveryPhoto {
        if let kept = photos?.photo(for: id) { return kept }
        let photo = try await service.deliveryPhoto(shipmentID: id)
        try? photos?.save(photo, for: id)
        return photo
    }

    func setDestination(_ destination: String?, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setDestination(shipmentID: id, destination)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
        keepChanges()
    }

    func setArchived(_ archived: Bool, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setArchived(shipmentID: id, archived)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
        keepChanges()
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
        keepChanges()
        return updated
    }

    private func refreshWhenConnectionReturns() {
        Task { [weak self] in
            for await _ in Connectivity.restorations() {
                await self?.refreshAfterFailure()
            }
        }
    }

    private func refreshAfterFailure() async {
        await activeRefresh?.task.value
        if state.failure != nil { await refresh() }
    }

    private func keepChanges() {
        publishSnapshot()
        guard let asOf = state.asOf else { return }
        try? cache.save(LastKnownShipments(fetchedAt: asOf, shipments: shipments, unreadable: unreadable))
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
        keepChanges()
    }
}
