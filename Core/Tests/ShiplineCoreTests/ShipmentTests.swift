import Foundation
import ShiplineCore
import Testing

@Test func aShipmentWithoutEventsAwaitsTheCarrier() throws {
    let shipment = Shipment(trackingNumber: try #require(TrackingNumber("1Z999AA10123456784")), carrier: .ups)
    #expect(shipment.status == .awaitingCarrier)
    #expect(!shipment.status.isTerminal)
}

@Test func statusComesFromTheNewestEventWhateverTheOrder() throws {
    let deliveredAt = Date(timeIntervalSince1970: 1_800_000_000)
    let shipment = Shipment(
        trackingNumber: try #require(TrackingNumber("9205590164917312751089")),
        carrier: .usps,
        events: [
            TrackingEvent(occurredAt: deliveredAt, status: .delivered(at: deliveredAt), summary: "Delivered"),
            TrackingEvent(occurredAt: deliveredAt - 3_600, status: .outForDelivery, summary: "Out for delivery"),
        ]
    )
    #expect(shipment.status == .delivered(at: deliveredAt))
    #expect(shipment.status.isTerminal)
    #expect(shipment.timeline.map(\.summary) == ["Delivered", "Out for delivery"])
}

@Test func shipmentsRoundTripThroughJSON() throws {
    let shipment = Shipment(
        trackingNumber: try #require(TrackingNumber("TBA123456789012")),
        carrier: .amazon,
        label: "Headphones",
        events: [TrackingEvent(occurredAt: Date(timeIntervalSince1970: 0), status: .exception(reason: "Damaged"), summary: "Damaged")]
    )
    let decoded = try JSONDecoder().decode(Shipment.self, from: JSONEncoder().encode(shipment))
    #expect(decoded == shipment)
}

@Test func aPickupPINBecomesTheSmartPackageRoomQRPayload() {
    let ready = Date(timeIntervalSince1970: 0)
    #expect(PickupInfo(room: "Package Room 3", pin: "802414", readyAt: ready).qrPayload == "PIN::802414")
    #expect(PickupInfo(room: "Package Room 3", readyAt: ready).qrPayload == nil)
}

@Test func searchFindsAnAmazonItemByAnyWordOfItsNameOrItsOrderNumber() throws {
    let shipment = TrackedShipment(
        id: "s1",
        shipment: Shipment(trackingNumber: try #require(TrackingNumber("TBA123456789012")), carrier: .amazon, label: "Anker USB-C Charger"),
        updatedAt: Date(timeIntervalSince1970: 0),
        orderID: "113-5551234-0000000"
    )
    #expect(shipment.matches(search: "charger"))
    #expect(shipment.matches(search: "anker charger"))
    #expect(shipment.matches(search: "113-5551234"))
    #expect(shipment.matches(search: "amazon"))
    #expect(!shipment.matches(search: "anker headphones"))
}

@Test func anUnshippedOrderDefaultsToOrderedStatusAndMatchesSearch() {
    let pending = Shipment(tracking: .notYetShipped, label: "Roland FP-10")
    #expect(pending.isNotYetShipped)
    #expect(pending.carrier == nil)
    #expect(pending.trackingNumber == nil)
    #expect(pending.status == .ordered)
    #expect(!pending.status.isTerminal)
    #expect(pending.status.title == "Not yet shipped")
    #expect(pending.status.symbol == "bag")

    let tracked = TrackedShipment(
        id: "p1",
        shipment: pending,
        updatedAt: Date(timeIntervalSince1970: 0),
        destination: "Home",
        orderID: "1000000001",
        items: ["Roland FP-10 Value Bundle Kit (Black)"],
        merchant: "B&H Photo"
    )
    #expect(tracked.isNotYetShipped)
    #expect(tracked.sourceDisplayName == "B&H Photo")
    #expect(tracked.matches(search: "b&h"))
    #expect(tracked.matches(search: "roland bundle"))
    #expect(tracked.matches(search: "1000000001"))
    #expect(tracked.matches(search: "home"))
    #expect(!tracked.matches(search: "ups"))

    let merchantOnly = TrackedShipment(id: "p2", shipment: Shipment(), updatedAt: .distantPast, merchant: "Sweetwater")
    #expect(merchantOnly.title == "Sweetwater")
    let orderOnly = TrackedShipment(id: "p3", shipment: Shipment(), updatedAt: .distantPast, orderID: "9001")
    #expect(orderOnly.title == "Order 9001")
    let bare = TrackedShipment(id: "p4", shipment: Shipment(), updatedAt: .distantPast)
    #expect(bare.title == "Order")
}

@Test func aPromotedShipmentWithOnlyAnOrderConfirmedEventAwaitsTheCarrier() throws {
    let confirmed = TrackingEvent(occurredAt: Date(timeIntervalSince1970: 1_800_000_000), status: .ordered, summary: "Order confirmed")
    let promoted = Shipment(
        trackingNumber: try #require(TrackingNumber("1Z999AA10123456784")),
        carrier: .ups,
        events: [confirmed]
    )
    #expect(promoted.status == .awaitingCarrier)

    let scanned = Shipment(
        trackingNumber: try #require(TrackingNumber("1Z999AA10123456784")),
        carrier: .ups,
        events: [
            confirmed,
            TrackingEvent(occurredAt: Date(timeIntervalSince1970: 1_800_003_600), status: .inTransit, summary: "Departed facility"),
        ]
    )
    #expect(scanned.status == .inTransit)
}
