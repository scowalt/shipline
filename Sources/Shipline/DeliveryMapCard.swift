import MapKit
import ShiplineCore
import SwiftUI

struct DeliveryMapCard: View {
    let routes: [(shipment: TrackedShipment, route: Route)]
    @State private var geocoder = Geocoder.shared

    init(shipments: [TrackedShipment], places: [Place]) {
        routes = shipments
            .filter { !$0.status.isTerminal && !$0.isNotYetShipped }
            .map { ($0, Route(shipment: $0, places: places)) }
            .filter { $0.route.destinationPlace != nil }
    }

    var isWorthShowing: Bool { routes.contains { $0.route.current != nil } }

    private var queries: [GeocodeQuery] {
        var seen: Set<GeocodeQuery> = []
        return routes.flatMap { item in
            [item.route.current?.place, item.route.destination].compactMap(\.self).map(item.route.query(for:))
        }
        .filter { seen.insert($0).inserted }
    }

    private var pins: [(id: String, point: MapPoint)] {
        routes.compactMap { item in
            guard let current = item.route.current, let coordinate = geocoder.coordinate(for: item.route.query(for: current.place)) else { return nil }
            return (item.shipment.id, MapPoint(coordinate))
        }
    }

    private var homes: [(place: StopPlace, coordinate: Coordinate)] {
        var seen: Set<StopPlace> = []
        return routes.compactMap { item in
            guard let destination = item.route.destination, seen.insert(destination).inserted,
                  let coordinate = geocoder.coordinate(for: item.route.query(for: destination)) else { return nil }
            return (destination, coordinate)
        }
    }

    private var unlocated: [String] {
        routes.filter { item in
            guard let current = item.route.current else { return true }
            return geocoder.isMissing(item.route.query(for: current.place))
        }
        .map(\.shipment.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                map(width: proxy.size.width, height: proxy.size.height)
            }
            .frame(height: 200)
            Text(MapCardSummary.text(onMap: pins.count, unlocated: unlocated))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
        }
        .task(id: queries) { await geocoder.resolve(queries) }
    }

    @ViewBuilder private func map(width: Double, height: Double) -> some View {
        let points = pins.map(\.point) + homes.map(\.coordinate).map(MapPoint.init)
        if let frame = MapRect.fitting(points, padding: 0.25, minimumMeters: 6_000) {
            let separation = 30 / frame.pointsPerUnit(width: width, height: height)
            let clusters = PinClusters.group(pins, minimumSeparation: separation)
            let atHome = { (home: Coordinate, cluster: PinCluster<String>) in cluster.center.distance(to: MapPoint(home)) < separation }
            Map(initialPosition: frame.camera, interactionModes: []) {
                ForEach(homes, id: \.place) { home in
                    Annotation(home.place.name, coordinate: home.coordinate.location) {
                        HomePin(place: home.place)
                            .overlay(alignment: .topTrailing) {
                                let here = clusters.filter { atHome(home.coordinate, $0) }.flatMap(shipments(in:))
                                if !here.isEmpty { ClusterPin(shipments: here).offset(x: 14, y: -12) }
                            }
                    }
                }
                ForEach(clusters.filter { cluster in !homes.contains { atHome($0.coordinate, cluster) } }, id: \.self) { cluster in
                    Annotation("", coordinate: cluster.center.coordinate.location) { ClusterPin(shipments: shipments(in: cluster)) }
                }
            }
            .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
            .id(frame)
        } else {
            Rectangle().fill(.quaternary).overlay { ProgressView() }
        }
    }

    private func shipments(in cluster: PinCluster<String>) -> [TrackedShipment] {
        cluster.members.compactMap { id in routes.first { $0.shipment.id == id }?.shipment }
    }
}

private struct ClusterPin: View {
    let shipments: [TrackedShipment]

    var body: some View {
        Group {
            if shipments.count == 1, let shipment = shipments.first {
                Circle()
                    .fill(shipment.status.tint)
                    .stroke(.white, lineWidth: 2.5)
                    .frame(width: 16, height: 16)
            } else {
                Text(shipments.count, format: .number)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.blue, in: .circle)
                    .overlay { Circle().stroke(.white, lineWidth: 2.5) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shipments.map(\.title).joined(separator: ", "))
    }
}
