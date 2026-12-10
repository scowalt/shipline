import MapKit
import Observation
import ShiplineCore
import ShiplineKit
import SwiftUI

@Observable
final class Geocoder {
    static let shared = Geocoder(cache: DemoShipmentSource.isActive ? .fixed(SampleShipments.coordinates) : .onDevice())

    private enum Resolution {
        case found(Coordinate)
        case missing
    }

    private var resolved: [String: Resolution] = [:]
    @ObservationIgnored private let cache: GeocodeCache

    init(cache: GeocodeCache) {
        self.cache = cache
    }

    func coordinate(for query: GeocodeQuery) -> Coordinate? {
        if case .found(let coordinate) = resolved[query.key] { return coordinate }
        return nil
    }

    func isMissing(_ query: GeocodeQuery) -> Bool {
        if case .missing = resolved[query.key] { return true }
        return false
    }

    func isSettled(_ queries: [GeocodeQuery]) -> Bool {
        queries.allSatisfy { resolved[$0.key] != nil }
    }

    func located(_ route: Route) -> [(stop: RouteStop, coordinate: Coordinate)] {
        route.stops.compactMap { stop in coordinate(for: route.query(for: stop.place)).map { (stop, $0) } }
    }

    func home(_ route: Route) -> Coordinate? {
        route.destination.flatMap { coordinate(for: route.query(for: $0)) }
    }

    func resolve(_ queries: [GeocodeQuery]) async {
        for query in queries where resolved[query.key] == nil {
            let coordinate = await cache.coordinate(for: query)
            resolved[query.key] = coordinate.map(Resolution.found) ?? .missing
        }
    }
}

extension Coordinate {
    var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension MapRect {
    var camera: MapCameraPosition {
        let world = MKMapSize.world
        return .rect(MKMapRect(x: x * world.width, y: y * world.height, width: width * world.width, height: height * world.height))
    }
}
