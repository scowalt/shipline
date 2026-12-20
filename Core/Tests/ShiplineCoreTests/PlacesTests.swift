import Foundation
import ShiplineCore
import Testing

private let home = Place(name: "Home", address: PostalAddress(lines: ["100 Example Avenue, Apt 4B", "Springfield, IL 99901"]))
private let office = Place(name: "Office", address: PostalAddress(lines: ["Fixture Corp", "200 Sample St.", "Suite 300", "Shelbyville, IL 99902"]))
private let cabin = Place(name: "Cabin", address: PostalAddress(lines: ["9 Test Rd", "Springfield, IL 99903"]))

private func shipment(_ id: String, status: DeliveryStatus = .inTransit, destination: String? = nil, city: String? = nil, manual: Bool = false, expected: Date? = nil) -> TrackedShipment {
    TrackedShipment(
        id: id,
        shipment: Shipment(trackingNumber: TrackingNumber("1Z\(id)0000")!, carrier: .ups, estimate: expected.map(DeliveryEstimate.day), events: [TrackingEvent(occurredAt: .distantPast, status: status, summary: "x")]),
        updatedAt: .distantPast,
        destination: destination,
        destinationCity: city,
        destinationManual: manual
    )
}

@Test func anAddressSplitsIntoStreetCityStateAndZip() {
    let address = PostalAddress(lines: ["Pat Example", "100 Example Ave", "Apt 4B", "Springfield, IL 99901-1234", "United States"])
    #expect(address.street == "100 Example Ave Apt 4B")
    #expect(address.city == "Springfield")
    #expect(address.state == "IL")
    #expect(address.zip == "99901")
}

@Test func aShipToMatchesItsPlaceDespiteCasePunctuationAndApartmentFormatting() {
    for street in ["100 EXAMPLE AVE #4B", "100 example ave., apt. 4-b", "100 Example Avenue Unit 4B"] {
        let shipTo = PostalAddress(lines: ["PAT EXAMPLE", street, "SPRINGFIELD, IL 99901"])
        #expect(PlaceMatcher.place(for: shipTo, in: [office, home])?.name == "Home")
    }
    let suite = PostalAddress(lines: ["200 SAMPLE STREET STE 300", "Shelbyville IL 99902"])
    #expect(PlaceMatcher.place(for: suite, in: [home, office])?.name == "Office")
}

@Test func aDifferentStreetOrZipMatchesNoPlace() {
    #expect(PlaceMatcher.place(for: PostalAddress(lines: ["100 Example Ave Apt 4C", "Springfield, IL 99901"]), in: [home]) == nil)
    #expect(PlaceMatcher.place(for: PostalAddress(lines: ["100 Example Ave Apt 4B", "Springfield, IL 99909"]), in: [home]) == nil)
    #expect(PlaceMatcher.place(for: PostalAddress(lines: ["Springfield, IL 99901"]), in: [home]) == nil)
}

@Test func aCityMatchesAPlaceOnlyWhenItIsTheOnlyOneThere() {
    #expect(PlaceMatcher.place(forCity: "Shelbyville, IL", in: [home, office, cabin])?.name == "Office")
    #expect(PlaceMatcher.place(forCity: "SPRINGFIELD, IL", in: [home, office, cabin]) == nil)
    #expect(PlaceMatcher.place(forCity: "Springfield, IL", in: [home, office])?.name == "Home")
    #expect(PlaceMatcher.place(forCity: "Springfield, MO", in: [home]) == nil)
}

@Test func aCityMatchesAPlaceDespiteAbbreviatedSaintMountAndFort() {
    let parents = Place(name: "Parents", address: PostalAddress(lines: ["5 Fixture Ln", "St. Charles, IL 99904"]))
    let lake = Place(name: "Lake", address: PostalAddress(lines: ["6 Sample Dr", "Mount Pleasant, MI 99905"]))
    #expect(PlaceMatcher.place(forCity: "Saint Charles, IL", in: [parents, lake])?.name == "Parents")
    #expect(PlaceMatcher.place(forCity: "ST CHARLES, IL", in: [parents, lake])?.name == "Parents")
    #expect(PlaceMatcher.place(forCity: "Mt. Pleasant, MI", in: [parents, lake])?.name == "Lake")
    #expect(PlaceMatcher.place(forCity: "Fort Charles, IL", in: [parents, lake]) == nil)
}

@Test func sectionsListPlacesThenCitiesThenUnknown() {
    let sections = DeliveryGroups.sections([
        shipment("a"),
        shipment("b", city: "Springfield, IL"),
        shipment("c", destination: "Office"),
        shipment("d", city: "Ogdenville, OR"),
        shipment("e", destination: "Home"),
        shipment("f", city: "Shelbyville, IL"),
        shipment("g", city: "Capital City, WA"),
    ], places: [home, office, cabin])
    #expect(sections.map(\.title) == ["Home", "Office", "Capital City, WA", "Ogdenville, OR", "Springfield, IL", "Unknown"])
    #expect(sections[1].shipments.map(\.id) == ["c", "f"])
}

@Test func aManualChoiceWinsOverTheCityMatch() {
    let sections = DeliveryGroups.sections([
        shipment("a", destination: "Home", city: "Shelbyville, IL", manual: true),
        shipment("b", city: "Shelbyville, IL", manual: true),
    ], places: [home, office])
    #expect(sections.map(\.title) == ["Home", "Shelbyville, IL"])
}

@Test func deliveredShipmentsSinkBelowActiveOnesInTheirSection() {
    let sections = DeliveryGroups.sections([
        shipment("a", status: .delivered(at: .distantPast), destination: "Home"),
        shipment("b", destination: "Home"),
        shipment("c", status: .returnedToSender, destination: "Home"),
        shipment("d", status: .outForDelivery, destination: "Home"),
    ], places: [home])
    #expect(sections[0].shipments.map(\.id) == ["d", "b", "a", "c"])
}

@Test func shipmentsInASectionSortByExpectedThenDeliveredDate() {
    let day = { (n: Double) in Date(timeIntervalSince1970: n * 86_400) }
    let sections = DeliveryGroups.sections([
        shipment("late", destination: "Home", expected: day(9)),
        shipment("old", status: .delivered(at: day(1)), destination: "Home"),
        shipment("none", destination: "Home"),
        shipment("soon", destination: "Home", expected: day(3)),
        shipment("new", status: .delivered(at: day(5)), destination: "Home"),
        shipment("out", status: .outForDelivery, destination: "Home", expected: day(4)),
    ], places: [home])
    #expect(sections[0].shipments.map(\.id) == ["out", "soon", "late", "none", "new", "old"])
}

@Test func trackedShipmentsSortBeforeUnshippedOrdersOnTheSameDayAndUndatedSinkBeforeDelivered() {
    let day = { (n: Double) in Date(timeIntervalSince1970: n * 86_400) }
    let pending = { (id: String, expected: Date?) in
        TrackedShipment(
            id: id,
            shipment: Shipment(tracking: .notYetShipped, label: id, estimate: expected.map(DeliveryEstimate.day)),
            updatedAt: .distantPast,
            destination: "Home",
            merchant: "B&H Photo"
        )
    }
    let sections = DeliveryGroups.sections([
        pending("pending_undated", nil),
        shipment("done", status: .delivered(at: day(2)), destination: "Home"),
        pending("pending_day3", day(3)),
        shipment("tracked_undated", status: .awaitingCarrier, destination: "Home"),
        shipment("tracked_day3", destination: "Home", expected: day(3)),
        pending("pending_day2", day(2)),
    ], places: [home])
    #expect(sections[0].shipments.map(\.id) == [
        "pending_day2",
        "tracked_day3",
        "pending_day3",
        "tracked_undated",
        "pending_undated",
        "done",
    ])
}

@Test func aShipToIsReadFromAnAddressBlockBeforeScrubbing() {
    let html = """
    <div class="od-shipping-address-container"><h5>Ship to</h5><ul class="displayAddressUL">
    <li class="displayAddressFullName">Pat Example</li><li class="displayAddressAddressLine1">100 EXAMPLE AVE APT 4B</li>
    <li class="displayAddressCityStateOrRegionPostalCode"><span>SPRINGFIELD,</span> <span>IL</span> <span>99901-0001</span></li>
    <li class="displayAddressCountryName">United States</li></ul></div>
    """
    let shipTo = AmazonOrders.shipTo(inPage: html)
    #expect(shipTo?.street == "100 EXAMPLE AVE APT 4B")
    #expect(shipTo?.zip == "99901")
    #expect(shipTo.flatMap { PlaceMatcher.place(for: $0, in: [home]) }?.name == "Home")
    #expect(!AmazonScrubber.scrub(html, identifiers: AmazonScrubber.identifiers(in: html)).contains("EXAMPLE AVE"))
}

@Test func pagesWithoutAShipToHaveNone() throws {
    let page = try String(contentsOf: Fixtures.directory.appending(path: "amazon/track-shipped.html"), encoding: .utf8)
    #expect(AmazonOrders.shipTo(inPage: page) == nil)
}

@Test func amazonSyncSendsTheMatchedPlaceName() throws {
    let package = AmazonOrders.package(inTrackPage: try String(contentsOf: Fixtures.directory.appending(path: "amazon/track-ups.html"), encoding: .utf8))
    let number = try #require(package.trackingNumber)
    let delivery = AmazonDelivery(orderID: "1", headline: "Arriving", titles: ["Lamp"], trackURL: URL(string: "https://www.amazon.com/progress-tracker/package?orderId=1")!)
    guard case .add(let request) = AmazonSync.step(for: package, delivery: delivery, existing: [], destination: "Home") else { Issue.record("expected add"); return }
    #expect(request.destination == "Home")

    let known = TrackedShipment(id: "k", shipment: Shipment(trackingNumber: number, carrier: .ups), updatedAt: .distantPast, orderIDs: ["1"], items: ["Lamp"])
    guard case .placeKnown("k", let update) = AmazonSync.step(for: package, delivery: delivery, existing: [known], destination: "Home") else { Issue.record("expected placeKnown"); return }
    #expect(update.destination == "Home")
    var manual = known
    manual.destinationManual = true
    #expect(AmazonSync.step(for: package, delivery: delivery, existing: [manual], destination: "Home") == .alreadyTracked(id: "k"))
    #expect(AmazonSync.step(for: package, delivery: delivery, existing: [known]) == .alreadyTracked(id: "k"))
}

@Test func placesTravelAsIdNameAndAddressLines() throws {
    let api = ShiplineAPI(token: "t")
    let request = api.replacePlaces([home])
    #expect(request.method == .put)
    #expect(request.url.absoluteString == "https://shipline.scowalt.com/v1/places")
    let body = try #require(request.body)
    let sent = try #require(JSONSerialization.jsonObject(with: body) as? [String: [[String: Any]]])
    #expect(sent["places"]?.first?["id"] as? String == home.id.uuidString)
    #expect(sent["places"]?.first?["name"] as? String == "Home")
    #expect(sent["places"]?.first?["address_lines"] as? [String] == home.address.lines)
    #expect(api.listPlaces().method == .get)

    let reply = #"{"places":[{"id":"\#(office.id.uuidString)","name":"Office","address_lines":\#(String(decoding: try JSONEncoder().encode(office.address.lines), as: UTF8.self))}]}"#
    let decoded = try JSONDecoder().decode(PlaceList.self, from: Data(reply.utf8))
    #expect(decoded.places == [office])
    #expect(decoded.places[0].address.street == "200 Sample St. Suite 300")
}

@Test func aDeviceJoiningTheSharedListKeepsServerOrderAndAddsOnlyItsOwnPlaces() {
    #expect(PlaceList.joining(server: [office, home], local: [cabin, home]) == [office, home, cabin])
    #expect(PlaceList.joining(server: [], local: [home]) == [home])
    #expect(PlaceList.joining(server: [office], local: []) == [office])
}

