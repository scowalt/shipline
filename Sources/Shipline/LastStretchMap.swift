import MapKit
import ShiplineCore
import SwiftUI

struct RouteCard: View {
    let route: Route
    let shipment: TrackedShipment
    @State private var geocoder = Geocoder.shared
    @State private var showingRoute = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LastStretchMap(route: route, status: shipment.status, geocoder: geocoder)
                .contentShape(.rect)
                .onTapGesture { if !route.stops.isEmpty { showingRoute = true } }
                .accessibilityAddTraits(route.stops.isEmpty ? [] : .isButton)
            if let notice = route.unscannedNotice(carrier: shipment.carrier) {
                Label(notice, systemImage: "tag")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                RouteStrip(route: route)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        .task(id: route.queries) { await geocoder.resolve(route.queries) }
        .sheet(isPresented: $showingRoute) { FullRouteSheet(route: route, geocoder: geocoder) }
    }
}

struct LastStretchMap: View {
    let route: Route
    let status: DeliveryStatus
    let geocoder: Geocoder

    private var located: [(stop: RouteStop, coordinate: Coordinate)] { geocoder.located(route) }
    private var home: Coordinate? { geocoder.home(route) }

    private var frame: MapRect? { LastStretch.frame(located: located.map(\.coordinate), home: home) }

    var body: some View {
        if let frame {
            Map(initialPosition: frame.camera, interactionModes: []) {
                RouteContent(route: route, located: located, home: home)
            }
            .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
            .id(frame)
            .frame(height: route.stops.isEmpty ? 150 : 190)
            .overlay(alignment: .topLeading) { chip }
        } else if !geocoder.isSettled(route.queries) {
            Rectangle()
                .fill(.quaternary)
                .frame(height: route.stops.isEmpty ? 150 : 190)
                .overlay { ProgressView() }
        }
    }

    @ViewBuilder private var chip: some View {
        let current = route.current.flatMap { geocoder.coordinate(for: route.query(for: $0.place)) }
        if let text = route.chip(metersToDestination: current.flatMap { here in home.map(here.meters(to:)) }) {
            Label(text, systemImage: status.symbol)
                .font(.footnote.weight(.semibold))
                .labelStyle(ChipLabelStyle(tint: status.tint))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.background, in: .capsule)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .padding(12)
        }
    }
}

private struct ChipLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(tint)
            configuration.title.foregroundStyle(.primary)
        }
    }
}

struct RouteContent: MapContent {
    let route: Route
    let located: [(stop: RouteStop, coordinate: Coordinate)]
    let home: Coordinate?

    private var currentIsLocated: Bool { located.last?.stop == route.current }

    var body: some MapContent {
        if located.count > 1 {
            MapPolyline(coordinates: located.map(\.coordinate.location))
                .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        if let current = located.last, currentIsLocated, !route.hasArrived, let home {
            MapPolyline(coordinates: [current.coordinate.location, home.location])
                .stroke(.orange, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [2, 6]))
        }
        ForEach(Array(located.enumerated()), id: \.offset) { index, item in
            if !(index == located.count - 1 && currentIsLocated), item.stop.place != route.destination {
                Annotation(item.stop.place.name, coordinate: item.coordinate.location) { StopDot(isCurrent: false) }
            }
        }
        if let destination = route.destination, let home {
            Annotation(destination.name, coordinate: home.location) { HomePin(place: destination) }
        }
        if let current = located.last, currentIsLocated, !route.hasArrived {
            Annotation(current.stop.place.name, coordinate: current.coordinate.location) { StopDot(isCurrent: true) }
        }
    }
}

struct StopDot: View {
    let isCurrent: Bool

    var body: some View {
        if isCurrent {
            Circle()
                .fill(.orange)
                .stroke(.white, lineWidth: 2.5)
                .frame(width: 16, height: 16)
                .background { Circle().fill(.orange.opacity(0.22)).frame(width: 30, height: 30) }
        } else {
            Circle()
                .fill(.white)
                .stroke(.blue, lineWidth: 3)
                .frame(width: 11, height: 11)
        }
    }
}

struct HomePin: View {
    let place: StopPlace

    var body: some View {
        Image(systemName: place.symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color(white: 0.11), in: .circle)
            .padding(2)
            .background(.white.opacity(0.9), in: .circle)
    }
}

extension StopPlace {
    var symbol: String {
        switch self {
        case .place: "house.fill"
        case .city: "building.2.fill"
        }
    }
}

struct FullRouteSheet: View {
    let route: Route
    let geocoder: Geocoder
    @Environment(\.dismiss) private var dismiss

    private var located: [(stop: RouteStop, coordinate: Coordinate)] { geocoder.located(route) }
    private var home: Coordinate? { geocoder.home(route) }

    var body: some View {
        NavigationStack {
            List {
                if let frame = MapRect.fitting((located.map(\.coordinate) + [home].compactMap(\.self)).map(MapPoint.init), padding: 0.15, minimumMeters: 3_000) {
                    Map(initialPosition: frame.camera) {
                        RouteContent(route: route, located: located, home: home)
                    }
                    .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
                    .frame(height: 360)
                    .listRowInsets(EdgeInsets())
                }
                Section("Stops") {
                    ForEach(Array(route.stops.reversed().enumerated()), id: \.offset) { index, stop in
                        LabeledContent {
                            Text(dates(stop))
                        } label: {
                            Label(stop.place.title, systemImage: index == 0 ? "smallcircle.filled.circle" : "circle")
                                .foregroundStyle(index == 0 ? .orange : .primary)
                        }
                    }
                }
            }
            .navigationTitle("Route")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func dates(_ stop: RouteStop) -> String {
        let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let first = stop.firstScan.formatted(format)
        let last = stop.lastScan.formatted(format)
        return first == last ? first : "\(first) – \(last)"
    }
}
