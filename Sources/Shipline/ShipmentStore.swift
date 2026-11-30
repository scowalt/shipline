import Observation
import ShiplineCore
import ShiplineKit

@Observable
final class ShipmentStore {
    enum Load {
        case loading
        case loaded
        case failed(ShiplineAPIError)
    }

    private(set) var shipments: [TrackedShipment] = []
    private(set) var unreadable = 0
    private(set) var load: Load = .loading
    private let service: ShipmentService

    init(service: ShipmentService = ShipmentService()) {
        self.service = service
    }

    func refresh() async {
        do {
            let response = try await service.shipments()
            shipments = response.shipments
            unreadable = response.unreadable
            load = .loaded
        } catch {
            load = .failed(error)
        }
    }

    func setDestination(_ destination: String?, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setDestination(shipmentID: id, destination)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
    }

    func setArchived(_ archived: Bool, for id: String) async throws(ShiplineAPIError) {
        let updated = try await service.setArchived(shipmentID: id, archived)
        if let index = shipments.firstIndex(where: { $0.id == id }) { shipments[index] = updated }
    }

    var active: [TrackedShipment] { shipments.filter { !$0.isArchived } }
    var archived: [TrackedShipment] { shipments.filter(\.isArchived) }

    func add(_ request: AddShipmentRequest) async throws(ShiplineAPIError) {
        let added = try await service.add(request)
        shipments.removeAll { $0.id == added.id }
        shipments.insert(added, at: 0)
    }
}
