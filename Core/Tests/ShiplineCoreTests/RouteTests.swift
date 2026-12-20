import Foundation
import ShiplineCore
import Testing

private struct LocationCase: Decodable {
    struct Expected: Decodable {
        var kind: String
        var name: String?
        var state: String?
    }

    var location: String?
    var events: Int
    var expected: Expected

    var scanPlace: ScanPlace {
        switch expected.kind {
        case "city": .city(City(name: expected.name!, state: expected.state))
        case "packageRoom": .packageRoom
        default: .none
        }
    }
}

private let soma = Place(name: "SoMA", address: PostalAddress(lines: ["100 Example St", "New York, NY 10001"]))
private let parents = Place(name: "Parents", address: PostalAddress(lines: ["9 Sample Ln", "Saint Charles, IL 60174"]))

private func day(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

private func shipment(_ scans: [(String, String?)], destination: String? = nil, city: String? = nil, manual: Bool = false) throws -> TrackedShipment {
    TrackedShipment(
        id: "s",
        shipment: Shipment(
            trackingNumber: TrackingNumber("1Z0000000000000001")!,
            carrier: .fedex,
            events: try scans.map { TrackingEvent(occurredAt: try day($0.0), status: .inTransit, summary: "x", location: $0.1) }
        ),
        updatedAt: .distantPast,
        destination: destination,
        destinationCity: city,
        destinationManual: manual
    )
}

@Test func everyLocationStringInProductionReadsAsACityAPackageRoomOrNothing() throws {
    let cases = try Fixtures.decode([LocationCase].self, "route-locations.json")
    #expect(cases.compactMap(\.location).count == 44)
    #expect(cases.map(\.events).reduce(0, +) == 565)
    for item in cases {
        #expect(ScanPlace(location: item.location) == item.scanPlace, "\(item.location ?? "nil")")
    }
}

@Test func aUSPSFacilityNameInCapitalsReadsAsItsCity() {
    #expect(ScanPlace(location: "NEW YORK NY NETWORK DISTRIBUTION CENTER") == .city(City(name: "New York", state: "NY")))
    #expect(ScanPlace(location: "San Francisco, CA 94107") == .city(City(name: "San Francisco", state: "CA")))
    #expect(ScanPlace(location: "Brooklyn, NY, US") == .city(City(name: "Brooklyn", state: "NY")))
    #expect(ScanPlace(location: "Shipping Label Created, USPS Awaiting Item") == .none)
}

@Test func theFedExBeltRunsThroughFourCitiesAndEndsAtThePlace() throws {
    let belt = try shipment([
        ("2026-11-30T21:00:00Z", "Murfreesboro, TN"),
        ("2026-11-30T23:00:00Z", "Murfreesboro, TN"),
        ("2026-12-01T09:00:00Z", "Upper Allen Twp, PA"),
        ("2026-12-01T20:00:00Z", "Edison, NJ"),
        ("2026-12-02T07:16:00Z", "Brooklyn, NY"),
        ("2026-12-02T07:24:00Z", "Brooklyn, NY"),
    ], destination: "SoMA")
    let route = Route(shipment: belt, places: [parents, soma])
    #expect(route.stops.map(\.place.title) == ["Murfreesboro, TN", "Upper Allen Twp, PA", "Edison, NJ", "Brooklyn, NY"])
    #expect(route.current == RouteStop(place: .city(City(name: "Brooklyn", state: "NY")), firstScan: try day("2026-12-02T07:16:00Z"), lastScan: try day("2026-12-02T07:24:00Z")))
    #expect(route.destination == .place(soma))
    #expect(!route.hasArrived)
    #expect(route.chip(metersToDestination: 6_500) == "Brooklyn, NY · 4 mi away")
    #expect(route.unscannedNotice(carrier: .fedex) == nil)
}

@Test func amazonScansThatGoBackAndForthCollapseIntoOneStopPerPlaceInOrderOfTheLastScan() throws {
    let order = try shipment([
        ("2026-12-08T05:00:00Z", nil),
        ("2026-12-08T12:55:00Z", "Kearny"),
        ("2026-12-08T12:57:00Z", "Kearny"),
        ("2026-12-08T13:01:54Z", "New York, NY"),
        ("2026-12-08T20:33:00Z", "Kearny"),
        ("2026-12-08T23:13:00Z", "New York"),
        ("2026-12-08T23:15:01Z", "New York, NY"),
        ("2026-12-09T01:18:27Z", "Package Room 1"),
    ], destination: "SoMA")
    let route = Route(shipment: order, places: [soma])
    #expect(route.stops.map(\.place) == [.city(City(name: "Kearny")), .city(City(name: "New York", state: "NY")), .place(soma)])
    #expect(route.stops[0].firstScan == (try day("2026-12-08T12:55:00Z")))
    #expect(route.hasArrived)
    #expect(route.chip(metersToDestination: 0) == "At SoMA")
    #expect(route.query(for: route.stops[0].place) == GeocodeQuery(address: "Kearny", near: "100 Example St, New York, NY 10001"))
}

@Test func aCityWithNoStateTakesTheStateOfTheSameCityElsewhereInTheShipment() throws {
    let order = try shipment([
        ("2026-11-30T21:17:00Z", "West Chicago"),
        ("2026-11-30T21:52:00Z", "Saint Charles"),
    ], destination: "Parents", city: "Saint Charles, IL")
    let route = Route(shipment: order, places: [soma, parents])
    #expect(route.stops.map(\.place) == [.city(City(name: "West Chicago")), .city(City(name: "Saint Charles", state: "IL"))])
    #expect(route.queries == [
        GeocodeQuery(address: "West Chicago", near: "9 Sample Ln, Saint Charles, IL 60174"),
        GeocodeQuery(address: "Saint Charles, IL"),
        GeocodeQuery(address: "9 Sample Ln, Saint Charles, IL 60174"),
    ])
}

@Test func aPackageRoomScanCountsOnlyWhenThePackageIsGoingToAPlace() throws {
    let unplaced = try shipment([("2026-12-01T00:58:35Z", "Package Room 3")])
    let route = Route(shipment: unplaced, places: [soma])
    #expect(route.stops.isEmpty)
    #expect(route.destination == nil)
    #expect(route.unscannedNotice(carrier: .amazon) == nil)
    #expect(!route.showsMap(status: .inTransit))
}

@Test func aPackageWithNoLocatedScanSaysWhereItIsGoing() throws {
    let shorts = try shipment([("2026-12-08T22:01:00Z", nil), ("2026-12-08T22:02:00Z", "")], destination: "SoMA")
    let route = Route(shipment: shorts, places: [soma])
    #expect(route.current == nil)
    #expect(route.chip(metersToDestination: nil) == nil)
    #expect(route.unscannedNotice(carrier: .lasership) == "LaserShip hasn't scanned it anywhere yet. It's going to SoMA.")
    #expect(route.unscannedNotice(carrier: nil) == nil)
    #expect(route.showsMap(status: .preTransit))
    #expect(!route.showsMap(status: .ordered))
    #expect(!route.showsMap(status: .delivered(at: .distantPast)))
    #expect(route.queries == [GeocodeQuery(address: "100 Example St, New York, NY 10001")])
}

@Test func theDestinationFollowsTheListsGrouping() throws {
    let matched = Route(shipment: try shipment([], city: "New York, NY"), places: [soma])
    #expect(matched.destination == .place(soma))
    let manual = Route(shipment: try shipment([], city: "New York, NY", manual: true), places: [soma])
    #expect(manual.destination == .city(City(name: "New York", state: "NY")))
    #expect(manual.unscannedNotice(carrier: .ups) == "UPS hasn't scanned it anywhere yet. It's going to New York, NY.")
    let unknownPlace = Route(shipment: try shipment([("2026-12-02T07:24:00Z", "Brooklyn, NY")], destination: "Cabin"), places: [soma])
    #expect(unknownPlace.destination == nil)
    #expect(unknownPlace.chip(metersToDestination: 10) == "Brooklyn, NY")
}

@Test func aCityDestinationGetsNoDistance() throws {
    let route = Route(shipment: try shipment([("2026-11-30T21:17:00Z", "West Chicago, IL")], city: "Saint Charles, IL"), places: [])
    #expect(route.chip(metersToDestination: 12_000) == "West Chicago, IL")
}

@Test func distancesAreGreatCircleMilesRounded() {
    let newYork = Coordinate(latitude: 40.7128, longitude: -74.0060)
    let losAngeles = Coordinate(latitude: 34.0522, longitude: -118.2437)
    #expect(abs(newYork.meters(to: losAngeles) - 3_936_000) < 10_000)
    #expect(Distance.away(meters: 500) == "under 1 mi away")
    #expect(Distance.away(meters: 6_500) == "4 mi away")
}

@Test func everyDemoQueryHasAFixedCoordinate() {
    let places = [SampleShipments.home]
    let routes = SampleShipments.all(now: .now).map { Route(shipment: $0, places: places) }
    for query in routes.flatMap(\.queries) {
        #expect(SampleShipments.coordinates[query.address] != nil, "\(query.address)")
    }
    let shoes = routes.first { $0.stops.count == 4 }
    #expect(shoes?.stops.map(\.place.title) == ["Louisville, KY", "Salt Lake City, UT", "Sacramento, CA", "Oakland, CA"])
    #expect(routes.contains { $0.stops.isEmpty && $0.destination == .place(SampleShipments.home) })
}
