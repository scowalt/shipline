import Foundation
import ShiplineCore
import Testing

private func page(_ name: String) throws -> String {
    try String(contentsOf: Fixtures.directory.appending(path: "amazon/\(name).html"), encoding: .utf8)
}

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    chicago.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private let monday = date(2026, 11, 30, 9, 15)

@Test func orderHistoryListsEveryActiveDelivery() throws {
    let deliveries = AmazonOrders.deliveries(inOrderHistory: try page("order-history"))
    #expect(deliveries.map(\.headline) == [
        "Arriving today", "Arriving tomorrow", "Arriving Wednesday", "Arriving Thursday", "Arriving December 7", "Arriving December 10",
    ])
    #expect(deliveries.map(\.orderID) == ["4", "6", "5", "1", "2", "3"].map { "111-0000000-000000" + $0 })
    #expect(deliveries.allSatisfy { $0.stage == .underway })
    #expect(deliveries[0].titles.count == 3)
    #expect(deliveries[1].titles == ["Harborline Stainless Steel Travel Mug, 16oz, Smoky Blue"])
    #expect(deliveries[0].trackURL.absoluteString.hasPrefix("https://www.amazon.com/progress-tracker/package?"))
    #expect(deliveries[0].trackURL.query()?.contains("shipmentId=Fixture02") == true)
    #expect(deliveries[2].trackURL.query()?.contains("itemId=fixtureitem") == true)
}

@Test func anAmazonPackageOutForDeliveryHasItsTimeline() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-out-for-delivery"), now: monday, calendar: chicago)
    #expect(package.carrier == .amazon)
    #expect(package.carrierName == "Amazon")
    #expect(package.trackingNumber?.value == "TBA000000000001")
    #expect(package.headline == "Arriving today")
    #expect(package.milestone == .outForDelivery)
    #expect(package.status == .outForDelivery)
    #expect(package.estimate == .day(date(2026, 11, 30)))
    #expect(package.events.map(\.summary) == [
        "Package is out for delivery.",
        "Package being processed at carrier facility.",
        "Package arrived at a carrier facility.",
        "Package left the shipper facility",
    ])
    #expect(package.events.map(\.occurredAt) == [date(2026, 11, 30, 7, 44), date(2026, 11, 29, 19, 57), date(2026, 11, 29, 19, 40), date(2026, 11, 29)])
    #expect(package.events[0].location == "Springfield, US")
    #expect(package.events[3].location == nil)
    #expect(package.events[1].status == .inTransit)
    #expect(package.titles.count == 1)
    #expect(package.titles.first?.hasPrefix("Quillwork Travel Bluetooth Keyboard") == true)
}

@Test func aShippedAmazonPackageWithoutEventsUsesTheMilestone() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-shipped"), now: monday, calendar: chicago)
    #expect(package.carrier == .amazon)
    #expect(package.trackingNumber?.value == "TBA000000000002")
    #expect(package.events.isEmpty)
    #expect(package.milestone == .ordered)
    #expect(package.status == .preTransit)
    #expect(package.estimate == .day(date(2026, 12, 1)))
    #expect(package.titles == ["Harborline Stainless Steel Travel Mug, 16oz, Smoky Blue"])
}

@Test func aPackageNotYetShippedHasNoTrackingNumber() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-preparing"), now: monday, calendar: chicago)
    #expect(package.trackingNumber == nil)
    #expect(package.carrier == nil)
    #expect(package.estimate == .day(date(2026, 12, 2)))
    #expect(package.titles.first?.hasPrefix("Tallpine Tablet Floor Stand 65\"") == true)
}

@Test func aPackageHandedToUPSIsAUPSShipment() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-ups"), now: monday, calendar: chicago)
    #expect(package.carrier == .ups)
    #expect(package.trackingNumber?.value == "1Z999AA10123456784")
}

@Test func etaTextBecomesADay() {
    #expect(AmazonOrders.estimate(from: "Arriving December 7", now: monday, calendar: chicago) == .day(date(2026, 12, 7)))
    #expect(AmazonOrders.estimate(from: "Arriving January 3", now: date(2026, 12, 30), calendar: chicago) == .day(date(2027, 1, 3)))
    #expect(AmazonOrders.estimate(from: "Arriving Thursday", now: monday, calendar: chicago) == .day(date(2026, 12, 3)))
    #expect(AmazonOrders.estimate(from: "Delivered November 28", now: monday, calendar: chicago) == nil)
}

@Test func labelsAreShortItemTitles() {
    #expect(AmazonOrders.label(for: ["Harborline Stainless Steel Travel Mug, 16oz, Smoky Blue"]) == "Harborline Stainless Steel Travel Mug")
    #expect(AmazonOrders.label(for: ["Quillwork Travel Bluetooth Keyboard for Phones, Tablets - Graphite | Built-in cover", "Other"]) == "Quillwork Travel Bluetooth Keyboard for + 1 more")
    #expect(AmazonOrders.label(for: ["Short"]) == "Short")
    #expect(AmazonOrders.label(for: []) == nil)
}

@Test func aDeliveryIsJustDeliveredUntilTheDayAfterThenSettled() {
    let url = URL(string: "https://www.amazon.com/progress-tracker/package")!
    let stage = { (headline: String) in AmazonDelivery(orderID: nil, headline: headline, titles: [], trackURL: url).stage }
    #expect(stage("Delivered today") == .justDelivered)
    #expect(stage("Delivered yesterday") == .justDelivered)
    #expect(stage("Delivered November 28") == .settled)
    #expect(stage("Return started") == .settled)
    #expect(stage("Arriving today 3 PM – 7 PM") == .underway)
}

private let delivery = AmazonDelivery(orderID: "111-0000000-0000004", headline: "Arriving today", titles: ["Quillwork Travel Bluetooth Keyboard for Phones - Graphite", "Fernhook Tablet Case", "Brightline Stylus Pro"], trackURL: URL(string: "https://www.amazon.com/progress-tracker/package?shipmentId=Fixture02")!)

@Test func aTBAPackageIsReportedFromTheDevice() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-out-for-delivery"), now: monday, calendar: chicago)
    guard case .report(nil, let request, let update) = AmazonSync.step(for: package, delivery: delivery, existing: [], timeZone: chicago.timeZone) else {
        Issue.record("expected a report")
        return
    }
    #expect(request.carrier == .amazon)
    #expect(request.label == "Quillwork Travel Bluetooth Keyboard for + 2 more")
    #expect(update.status == .outForDelivery)
    #expect(update.events.count == 4)
    #expect(request.orderID == "111-0000000-0000004")
    #expect(update.orderID == "111-0000000-0000004")
    let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any]
    #expect(body?["order_id"] as? String == "111-0000000-0000004")
}

@Test func aKnownTBAPackageReusesItsShipment() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-shipped"), now: monday, calendar: chicago)
    let known = TrackedShipment(id: "s1", shipment: Shipment(trackingNumber: TrackingNumber("TBA000000000002")!, carrier: .amazon, label: nil, events: []), updatedAt: monday)
    guard case .report("s1", _, _) = AmazonSync.step(for: package, delivery: delivery, existing: [known]) else {
        Issue.record("expected a report for s1")
        return
    }
}

@Test func aUPSPackageIsAddedOnceForTheRelay() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-ups"), now: monday, calendar: chicago)
    let number = TrackingNumber("1Z999AA10123456784")!
    let card = AmazonDelivery(orderID: nil, headline: "Arriving tomorrow", titles: [], trackURL: delivery.trackURL)
    #expect(AmazonSync.step(for: package, delivery: card, existing: []) == .add(AddShipmentRequest(carrier: .ups, trackingNumber: number, label: "Harborline Stainless Steel Travel Mug", items: package.titles)))
    let known = TrackedShipment(id: "u1", shipment: Shipment(trackingNumber: number, carrier: .ups, label: nil, events: []), updatedAt: monday, items: package.titles)
    #expect(AmazonSync.step(for: package, delivery: card, existing: [known]) == .alreadyTracked(id: "u1"))
}

@Test func aSharedPackageGetsTheItemsOfEachOrderThatShipsInIt() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-ups"), now: monday, calendar: chicago)
    let number = TrackingNumber("1Z999AA10123456784")!
    let tripod = AmazonDelivery(orderID: "114-0000000-0000002", headline: "Arriving tomorrow", titles: ["Lamicall Tablet Floor Tripod"], trackURL: delivery.trackURL)
    let known = TrackedShipment(id: "u1", shipment: Shipment(trackingNumber: number, carrier: .ups, label: "Manta Pro Sleep Mask", events: []), updatedAt: monday, items: ["Manta Pro Sleep Mask"])
    guard case .add(let request) = AmazonSync.step(for: package, delivery: tripod, existing: [known]) else {
        Issue.record("expected the tripod to be added to the package")
        return
    }
    #expect(request.items == ["Lamicall Tablet Floor Tripod"])
    let merged = TrackedShipment(id: "u1", shipment: Shipment(trackingNumber: number, carrier: .ups, label: "Manta Pro Sleep Mask", events: []), updatedAt: monday, items: ["Manta Pro Sleep Mask", "Lamicall Tablet Floor Tripod"])
    #expect(merged.title == "Manta Pro Sleep Mask + 1 more")
    #expect(merged.matches(search: "tripod"))
}

@Test func anUnshippedAmazonOrderIsAddedAsPendingAndDeduplicated() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-preparing"), now: monday, calendar: chicago)
    let preparingCard = AmazonDelivery(
        orderID: "111-0000000-0000005",
        headline: "Arriving Wednesday",
        titles: [],
        trackURL: delivery.trackURL
    )
    guard case .add(let request) = AmazonSync.step(for: package, delivery: preparingCard, existing: [], destination: "Home", timeZone: chicago.timeZone) else {
        Issue.record("expected a pending order add")
        return
    }
    #expect(request.tracking == .notYetShipped)
    #expect(request.merchant == "Amazon")
    #expect(request.orderID == "111-0000000-0000005")
    #expect(request.destination == "Home")
    #expect(request.estimate == .day(date(2026, 12, 2)))
    #expect(request.items == package.titles)

    let knownPending = TrackedShipment(
        id: "p1",
        shipment: Shipment(tracking: .notYetShipped, label: request.label, estimate: .day(date(2026, 12, 2))),
        updatedAt: monday,
        destination: "Home",
        orderID: "111-0000000-0000005",
        items: package.titles,
        itemImages: package.images,
        merchant: "Amazon"
    )
    #expect(AmazonSync.step(for: package, delivery: preparingCard, existing: [knownPending], destination: "Home", timeZone: chicago.timeZone) == .alreadyTracked(id: "p1"))

    var clearedEstimate = package
    clearedEstimate.estimate = nil
    #expect(AmazonSync.step(for: clearedEstimate, delivery: preparingCard, existing: [knownPending], destination: "Home", timeZone: chicago.timeZone) == .alreadyTracked(id: "p1"))

    var shiftedEstimate = knownPending
    shiftedEstimate.shipment.estimate = .day(date(2026, 12, 4))
    guard case .add = AmazonSync.step(for: package, delivery: preparingCard, existing: [shiftedEstimate], destination: "Home", timeZone: chicago.timeZone) else {
        Issue.record("expected a re-add when estimate changed")
        return
    }

    let knownTracked = TrackedShipment(
        id: "t1",
        shipment: Shipment(trackingNumber: TrackingNumber("TBA000000000099")!, carrier: .amazon),
        updatedAt: monday,
        orderID: "111-0000000-0000005"
    )
    #expect(AmazonSync.step(for: package, delivery: preparingCard, existing: [knownTracked], destination: "Home", timeZone: chicago.timeZone) == .alreadyTracked(id: "t1"))

    let noOrderID = AmazonDelivery(orderID: nil, headline: "Arriving Wednesday", titles: [], trackURL: delivery.trackURL)
    #expect(AmazonSync.step(for: package, delivery: noOrderID, existing: [], timeZone: chicago.timeZone) == .notShippedYet)
}

@Test func syncVisitsAtMostTenActiveOrders() {
    let all = (0..<14).map { AmazonDelivery(orderID: nil, headline: $0 == 0 ? "Delivered today" : "Arriving today", titles: [], trackURL: URL(string: "https://www.amazon.com/t?\($0 % 12)")!) }
    let active = AmazonSync.due(all, existing: [])
    #expect(active.count == 10)
    #expect(active.first?.trackURL.query() == "1")
}

@Test func eachItemKeepsItsLargePictureFromTheOrderCard() {
    let card = #"""
    <div class="delivery-carousel-element"><a class="active-delivery__link" aria-label="Arriving tomorrow: track" href="/progress-tracker/package?orderId=114-1"></a>
    <img alt="Lamicall Tablet Floor Tripod" src="https://m.media-amazon.com/images/I/515Lvd7AJgL._SS142_.jpg" data-a-hires="https://m.media-amazon.com/images/I/515Lvd7AJgL._SS284_.jpg">
    <img alt="Mystery" src="data:image/gif;base64,R0lGOD"></div>
    """#
    let delivery = AmazonOrders.deliveries(inOrderHistory: card).first
    #expect(delivery?.titles == ["Lamicall Tablet Floor Tripod", "Mystery"])
    #expect(delivery?.images == ["Lamicall Tablet Floor Tripod": URL(string: "https://m.media-amazon.com/images/I/515Lvd7AJgL._SS284_.jpg")!])
}

@Test func itemPicturesTravelToTheServerAndBack() throws {
    let tripod = URL(string: "https://m.media-amazon.com/t.jpg")!
    let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .usps, trackingNumber: TrackingNumber("9300000000000000000024")!, items: ["Tripod"], itemImages: ["Tripod": tripod]))
    let body = try JSONSerialization.jsonObject(with: request.body!) as? [String: Any]
    #expect(body?["item_images"] as? [String: String] == ["Tripod": tripod.absoluteString])
    let listed = #"{"id":"s","carrier":"usps","tracking_number":"9300000000000000000024","label":null,"status":"InTransit","updated_at":"2026-12-01T00:00:00Z","events":[],"items":["Tripod","Mask"],"item_images":{"Tripod":"https://m.media-amazon.com/t.jpg"}}"#
    let shipment = try JSONDecoder().decode(TrackedShipment.self, from: Data(listed.utf8))
    #expect(shipment.items == ["Tripod", "Mask"])
    #expect(shipment.itemImages == ["Tripod": tripod])
}

@Test func aSharedPackageIsFoundByAnyOfItsOrderNumbers() throws {
    let listed = #"{"id":"s","carrier":"usps","tracking_number":"9300000000000000000024","label":null,"status":"InTransit","updated_at":"2026-12-01T00:00:00Z","events":[],"order_id":"112-0000000-0000003","order_ids":["113-0000000-0000001","114-0000000-0000002","112-0000000-0000003"]}"#
    let shipment = try JSONDecoder().decode(TrackedShipment.self, from: Data(listed.utf8))
    #expect(shipment.matches(search: "114-0000000"))
    #expect(shipment.matches(search: "113-0000000-0000001"))
    let older = #"{"id":"s","carrier":"usps","tracking_number":"9300000000000000000024","label":null,"status":"InTransit","updated_at":"2026-12-01T00:00:00Z","events":[],"order_id":"113-0000000-0000001"}"#
    #expect(try JSONDecoder().decode(TrackedShipment.self, from: Data(older.utf8)).orderIDs == ["113-0000000-0000001"])
}

@Test func aKnownPackageLearnsAnOrderNumberItHasNotSeen() throws {
    let package = AmazonOrders.package(inTrackPage: try page("track-ups"), now: monday, calendar: chicago)
    let number = TrackingNumber("1Z999AA10123456784")!
    let order = AmazonDelivery(orderID: "114-0000000-0000002", headline: "Arriving tomorrow", titles: package.titles, trackURL: delivery.trackURL)
    let known = TrackedShipment(id: "u1", shipment: Shipment(trackingNumber: number, carrier: .ups, label: nil, events: []), updatedAt: monday, orderIDs: ["113-0000000-0000001"], items: package.titles)
    guard case .add(let request) = AmazonSync.step(for: package, delivery: order, existing: [known]) else {
        Issue.record("expected the new order number to be sent")
        return
    }
    #expect(request.orderID == "114-0000000-0000002")
    var learned = known
    learned.orderIDs.append("114-0000000-0000002")
    #expect(AmazonSync.step(for: package, delivery: order, existing: [learned]) == .alreadyTracked(id: "u1"))
}

@Test func aPackageWhoseDriverIsNearbyIsStillOutForDelivery() throws {
    let delivered = try page("track-delivered-photo")
    let deliveredScan = try #require(delivered.range(of: "11:05 AM"))
    let rowStart = try #require(delivered.range(of: #"<div class="a-row a-spacing-medium">"#, options: .backwards, range: delivered.startIndex..<deliveredScan.lowerBound))
    let nextRow = try #require(delivered.range(of: #"<div class="a-row a-spacing-medium">"#, range: deliveredScan.upperBound..<delivered.endIndex))
    let nearby = delivered.replacingCharacters(in: rowStart.lowerBound..<nextRow.lowerBound, with: "")
    let tuesday = date(2026, 12, 8, 10, 58)

    let package = AmazonOrders.package(inTrackPage: nearby, now: tuesday, calendar: chicago)

    #expect(package.events.first?.summary == "Driver is nearby and arriving soon")
    #expect(package.events.first?.occurredAt == date(2026, 12, 8, 10, 57))
    #expect(package.status == .outForDelivery)
}
