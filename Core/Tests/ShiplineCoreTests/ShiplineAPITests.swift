import Foundation
import ShiplineCore
import Testing

private func fixtureShipments() throws -> [TrackedShipment] {
    try Fixtures.decode(ShipmentsResponse.self, "api/shipments.json").shipments
}

@Test func shipmentsDecodeWithTheirTimelines() throws {
    let shipments = try fixtureShipments()
    #expect(shipments.map(\.carrier) == [.ups, .usps])

    let delivered = shipments[0]
    #expect(delivered.title == "Headphones")
    #expect(delivered.trackingNumber.value == "1Z999AA10123456784")
    #expect(delivered.latestEvent?.summary == "Delivered")
    #expect(delivered.latestEvent?.location == "Springfield, IL")
    #expect(delivered.status == .delivered(at: Date(timeIntervalSinceReferenceDate: 816_379_800)))
    #expect(delivered.shipment.timeline.map(\.status).dropFirst() == [.outForDelivery, .preTransit])
    #expect(delivered.updatedAt == Date(timeIntervalSinceReferenceDate: 817_743_840.654))
}

@Test func aShipmentTheCarrierHasNotReportedAwaitsTheCarrier() throws {
    let pending = try fixtureShipments()[1]
    #expect(pending.status == .awaitingCarrier)
    #expect(pending.latestEvent == nil)
    #expect(pending.lastError == "page unreadable")
    #expect(pending.title == "USPS 9205590164917312751089")
}

@Test func listingSendsTheBearerToken() {
    let request = ShiplineAPI(token: "test-token").listShipments()
    #expect(request.method == .get)
    #expect(request.url.absoluteString == "https://shipline.scowalt.com/v1/shipments")
    #expect(request.headers["Authorization"] == "Bearer test-token")
}

@Test func addingPostsTheContractBody() throws {
    let number = try #require(TrackingNumber("1z999aa1 0123456784"))
    let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .ups, trackingNumber: number, label: "  Shoes "))
    #expect(request.method == .post)
    let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: String]
    #expect(body == ["carrier": "ups", "tracking_number": "1Z999AA10123456784", "label": "Shoes"])
}

@Test func aBlankLabelIsLeftOut() throws {
    let number = try #require(TrackingNumber("1Z999AA10123456784"))
    let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .ups, trackingNumber: number, label: "  "))
    let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: String]
    #expect(body?["label"] == nil)
}

@Test func carriersTheServerCannotTrackAreRefused() throws {
    let number = try #require(TrackingNumber("TBA123456789012"))
    #expect(throws: ShiplineAPIError.invalidRequest("Shipline can't track Amazon yet.")) {
        try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .amazon, trackingNumber: number))
    }
}

@Test func responsesMapToErrors() throws {
    #expect(throws: ShiplineAPIError.unauthorized) { try ShiplineAPI.check(HTTPResponse(status: 401, body: Data())) }
    #expect(throws: ShiplineAPIError.invalidRequest("tracking_number is required")) {
        try ShiplineAPI.check(HTTPResponse(status: 400, body: Data(#"{"error":{"code":"bad_request","message":"tracking_number is required"}}"#.utf8)))
    }
    #expect(throws: ShiplineAPIError.server(status: 502)) { try ShiplineAPI.check(HTTPResponse(status: 502, body: Data())) }
    #expect(throws: ShiplineAPIError.undecodable) {
        try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data("{}".utf8)))
    }
}
