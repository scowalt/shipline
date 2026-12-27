import Foundation
import ShiplineCore
import Testing

private func savedAndReadBack(_ shipments: [TrackedShipment]) throws -> [TrackedShipment] {
    let saved = LastKnownShipments(fetchedAt: Date(timeIntervalSince1970: 1_800_000_000), shipments: shipments, unreadable: 0)
    let read = try LastKnownShipments.decode(try saved.encoded())
    #expect(read.unreadable == 0)
    #expect(read.fetchedAt == saved.fetchedAt)
    return read.shipments
}

private func json(_ shipments: [TrackedShipment]) throws -> [[String: Any]] {
    let data = try LastKnownShipments(fetchedAt: .now, shipments: shipments, unreadable: 0).encoded()
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return try #require(body["shipments"] as? [[String: Any]])
}

private func served(_ body: String) throws -> [TrackedShipment] {
    try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8))).shipments
}

@Test(arguments: ["api/shipments.json", "api/shipments-production-shape.json", "api/pending-orders.json"])
func aServedShipmentIsReadBackUnchanged(fixture: String) throws {
    let shipments = try Fixtures.decode(ShipmentsResponse.self, fixture).shipments
    #expect(!shipments.isEmpty)
    #expect(try savedAndReadBack(shipments) == shipments)
}

@Test func everyStatusAndPickupIsReadBackUnchanged() throws {
    let samples = SampleShipments.all(now: try Date("2026-12-10T09:20:00Z", strategy: .iso8601))
    #expect(try savedAndReadBack(samples) == samples)
}

@Test func everyFieldOfAShipmentIsReadBack() throws {
    let start = try Date("2026-12-10T07:00:00Z", strategy: .iso8601)
    let item = "Studio Monitor Stands"
    let shipment = TrackedShipment(
        id: "s1",
        shipment: Shipment(
            trackingNumber: try #require(TrackingNumber("TBA000000000001")),
            carrier: .amazon,
            label: "Stands",
            estimate: .window(DateInterval(start: start, end: start + 4 * 3_600)),
            events: [TrackingEvent(occurredAt: start, status: .outForDelivery, summary: "Out for delivery", location: "Reno, NV")]
        ),
        updatedAt: start,
        lastError: "page unreadable",
        destination: "Home",
        destinationCity: "Reno, NV",
        destinationManual: true,
        archivedAt: start + 60,
        orderID: "114-0000000-0000001",
        orderIDs: ["114-0000000-0000001", "114-0000000-0000002"],
        pickup: PickupInfo(room: "Package Room 3", location: "Lobby", pin: "802414", readyAt: start),
        items: [item],
        itemImages: [item: try #require(URL(string: "https://example.test/stands.jpg"))],
        hasDeliveryPhoto: true,
        merchant: "Amazon",
        orderURL: URL(string: "https://example.test/orders/1")
    )
    #expect(try savedAndReadBack([shipment]) == [shipment])
}

@Test func datesKeepTheirMilliseconds() throws {
    let rows = (0..<1_000).map { millisecond in
        let fraction = String(1_000 + millisecond).dropFirst()
        return #"{"id":"\#(millisecond)","carrier":null,"tracking_number":null,"label":null,"updated_at":"2026-12-10T09:20:41.\#(fraction)Z","events":[]}"#
    }
    let shipments = try served(#"{"shipments":[\#(rows.joined(separator: ","))]}"#)
    #expect(shipments.count == 1_000)
    let once = try savedAndReadBack(shipments)
    #expect(once.map(\.updatedAt) == shipments.map(\.updatedAt))
    #expect(try savedAndReadBack(once).map(\.updatedAt) == shipments.map(\.updatedAt))
}

@Test func anEstimatedDayIsSavedAsACalendarDaySoItSurvivesTravel() throws {
    let shipments = try served("""
    {"shipments":[{"id":"a","carrier":"ups","tracking_number":"1Z0000000000000001","label":null,"updated_at":"2026-11-30T12:00:00Z",
      "estimated_delivery":"2026-12-03","events":[]}]}
    """)
    let row = try #require(try json(shipments).first)
    #expect(row["estimated_delivery"] as? String == "2026-12-03")
    #expect(row["estimated_window"] == nil)
    #expect(try savedAndReadBack(shipments) == shipments)
}

@Test func aRowThisBuildCannotReadIsCountedAndTheOthersStay() throws {
    let shipments = try Fixtures.decode(ShipmentsResponse.self, "api/shipments.json").shipments
    let saved = try LastKnownShipments(fetchedAt: .now, shipments: shipments, unreadable: 1).encoded()
    var body = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
    var rows = try #require(body["shipments"] as? [[String: Any]])
    rows[0]["carrier"] = "teleport"
    body["shipments"] = rows
    var skipped = 0
    let read = try LastKnownShipments.decode(try JSONSerialization.data(withJSONObject: body)) { skipped += 1 }
    #expect(read.shipments == Array(shipments.dropFirst()))
    #expect(read.unreadable == 2)
    #expect(skipped == 1)
    let restored = try LastKnownShipments.decode(try read.encoded()) { skipped += 1 }
    #expect(restored == read)
    #expect(skipped == 1)
}
