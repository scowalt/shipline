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
    #expect(delivered.trackingNumber?.value == "1Z999AA10123456784")
    #expect(delivered.latestEvent?.summary == "Delivered")
    #expect(delivered.latestEvent?.location == "Springfield, IL")
    #expect(delivered.status == .delivered(at: Date(timeIntervalSinceReferenceDate: 816_379_800)))
    #expect(delivered.shipment.timeline.map(\.status).dropFirst() == [.outForDelivery, .preTransit])
    #expect(delivered.updatedAt == Date(timeIntervalSinceReferenceDate: 817_743_840.654))
    #expect(!delivered.isArchived)
    #expect(shipments[1].archivedAt == Date(timeIntervalSinceReferenceDate: 816_861_600.123))
}

@Test func aShipmentFromAnUnknownCarrierDoesNotHideTheOthers() throws {
    let body = """
    {"shipments":[
      {"id":"a","carrier":"teleport","tracking_number":"TP0000000001","label":null,"updated_at":"2026-11-30T12:00:00Z","events":[]},
      {"id":"b","carrier":"lasership","tracking_number":"1LSCYM0000000000","label":"Air filters","updated_at":"2026-11-30T12:00:00Z","events":[]},
      {"id":"c","carrier":"amazon","tracking_number":"113-0000000-0000000","label":"Desk lamp","updated_at":"2026-11-30T12:00:00Z","events":[]}
    ]}
    """
    let shipments = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8))).shipments
    #expect(shipments.map(\.id) == ["b", "c"])
    #expect(shipments.map(\.carrier) == [.lasership, .amazon])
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
    let number = try #require(TrackingNumber("1234567890"))
    #expect(throws: ShiplineAPIError.invalidRequest("Shipline can't track DHL yet.")) {
        try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .dhl, trackingNumber: number))
    }
}

@Test func laserShipAndOnTracShipmentsCanBeAddedForTheServerToTrack() throws {
    for (carrier, text) in [(Carrier.lasership, "1LS000000000000"), (.ontrac, "C00000000000000")] {
        let number = try #require(TrackingNumber(text))
        let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: carrier, trackingNumber: number))
        let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: String]
        #expect(body == ["carrier": carrier.rawValue, "tracking_number": text])
    }
}

@Test func amazonShipmentsCanBeAddedForTheDeviceToTrack() throws {
    let number = try #require(TrackingNumber("TBA123456789012"))
    let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(carrier: .amazon, trackingNumber: number, label: "Mug"))
    let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: String]
    #expect(body?["carrier"] == "amazon")
}

@Test func deviceEventsAreAPutWithStatusNames() throws {
    let zone = TimeZone(identifier: "America/Chicago")!
    let at = Date(timeIntervalSince1970: 1_796_046_240)
    let update = DeviceUpdate(
        status: .outForDelivery,
        estimate: .day(at),
        events: [TrackingEvent(occurredAt: at, status: .outForDelivery, summary: "Package is out for delivery.", location: "Springfield, US")],
        timeZone: zone
    )
    let request = ShiplineAPI(baseURL: URL(string: "https://example.test")!, token: "t").putEvents(shipmentID: "abc", update)
    #expect(request.method == .put)
    #expect(request.url.absoluteString == "https://example.test/v1/shipments/abc/events")
    let data = try #require(request.body)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["source"] as? String == "device")
    #expect(body["status"] as? String == "OutForDelivery")
    #expect(body["estimated_delivery"] as? String == "2026-11-30")
    let event = try #require((body["events"] as? [[String: Any]])?.first)
    #expect(event["occurred_at"] as? String == "2026-11-30T07:44:00-06:00")
    #expect(event["status"] as? String == "OutForDelivery")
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

@Test func everyShipmentInAProductionShapedListDecodes() throws {
    let response = try Fixtures.decode(ShipmentsResponse.self, "api/shipments-production-shape.json")
    #expect(response.shipments.count == 13)
    #expect(response.unreadable == 0)
    #expect(Set(response.shipments.map(\.carrier)) == [.usps, .ups, .fedex, .amazon, .lasership])
}

@Test func aTimeWithoutAnOffsetIsReadAsEasternTime() throws {
    let body = """
    {"shipments":[{"id":"a","carrier":"usps","tracking_number":"9400100000000000000001","label":null,"updated_at":"2026-11-30T12:00:00Z",
      "events":[{"occurred_at":"2026-11-29T20:27:00","status":"InTransit","summary":"Arrived at Facility","location":null},
                {"occurred_at":"2026-07-04T09:00:00","status":"PreTransit","summary":"Shipping Label Created","location":null}]}]}
    """
    let response = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8)))
    let events = try #require(response.shipments.first).shipment.timeline
    #expect(events.map(\.occurredAt) == [
        try Date("2026-11-30T01:27:00Z", strategy: .iso8601),
        try Date("2026-07-04T13:00:00Z", strategy: .iso8601),
    ])
}

@Test func unreadableShipmentsAreCountedNotHidden() throws {
    let body = """
    {"shipments":[
      {"id":"a","carrier":"usps","tracking_number":"9400100000000000000001","label":null,"updated_at":"yesterday","events":[]},
      {"id":"b","carrier":"ups","tracking_number":"1Z0000000000000001","label":null,"updated_at":"2026-11-30T12:00:00Z","events":[]}
    ]}
    """
    let response = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8)))
    #expect(response.shipments.map(\.id) == ["b"])
    #expect(response.unreadable == 1)
    #expect(ShipmentsResponse.unreadableNotice(1) == "1 shipment couldn't be read")
    #expect(ShipmentsResponse.unreadableNotice(2) == "2 shipments couldn't be read")
}

@Test func anEventWithAStatusThisBuildDoesNotKnowIsSkippedAndTheShipmentStays() throws {
    let body = """
    {"shipments":[{"id":"a","carrier":"fedex","tracking_number":"554293849547","label":"Piano","updated_at":"2026-12-20T19:30:20Z",
      "events":[{"occurred_at":"2026-12-20T19:00:00Z","status":"PreTransit","summary":"Label created","location":null},
                {"occurred_at":"2026-12-18T12:00:00Z","status":"Teleported","summary":"Beamed up","location":null}]}]}
    """
    let response = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8)))
    #expect(response.unreadable == 0)
    #expect(try #require(response.shipments.first).shipment.timeline.map(\.status) == [.preTransit])
}

@Test func shipmentsDecodeTheirDestination() throws {
    let shipments = try Fixtures.decode(ShipmentsResponse.self, "api/shipments.json").shipments
    #expect(shipments[0].destination == "Office")
    #expect(shipments[0].destinationCity == "Springfield, IL")
    #expect(shipments[0].destinationManual)
    #expect(shipments[0].orderID == "114-0000000-0000001")
    #expect(shipments[1].orderID == nil)
    #expect(shipments[1].destination == nil)
    #expect(!shipments[1].destinationManual)
}

@Test func choosingADestinationIsAPatchThatCanClearIt() throws {
    let api = ShiplineAPI(token: "t")
    let chosen = api.setDestination(shipmentID: "s1", "Home")
    #expect(chosen.method == .patch)
    #expect(chosen.url.absoluteString == "https://shipline.scowalt.com/v1/shipments/s1")
    #expect(try JSONSerialization.jsonObject(with: try #require(chosen.body)) as? [String: String] == ["destination": "Home"])
    let cleared = try #require(api.setDestination(shipmentID: "s1", nil).body)
    #expect(String(decoding: cleared, as: UTF8.self) == #"{"destination":null}"#)
}

@Test func archivingIsAPatchThatCanBeUndone() throws {
    let api = ShiplineAPI(token: "t")
    let archived = api.setArchived(shipmentID: "s1", true)
    #expect(archived.method == .patch)
    #expect(archived.url.absoluteString == "https://shipline.scowalt.com/v1/shipments/s1")
    #expect(String(decoding: try #require(archived.body), as: UTF8.self) == #"{"archived":true}"#)
    #expect(String(decoding: try #require(api.setArchived(shipmentID: "s1", false).body), as: UTF8.self) == #"{"archived":false}"#)
}

@Test func registeringADeviceSendsItsHexTokenPlatformAndEnvironment() throws {
    let api = ShiplineAPI(token: "t")
    let token = PushDeviceToken(Data([0x0a, 0xff, 0x10]))
    #expect(token.hex == "0aff10")
    let registered = api.registerDevice(token, platform: .macos, environment: .sandbox)
    #expect(registered.method == .put)
    #expect(registered.url.absoluteString == "https://shipline.scowalt.com/v1/devices/0aff10")
    #expect(registered.headers["Authorization"] == "Bearer t")
    #expect(String(decoding: try #require(registered.body), as: UTF8.self) == #"{"environment":"sandbox","platform":"macos"}"#)
    let removed = api.unregisterDevice(token)
    #expect(removed.method == .delete)
    #expect(removed.url.absoluteString == "https://shipline.scowalt.com/v1/devices/0aff10")
}

@Test func aDeviceRegistrationCarriesItsPushToStartToken() throws {
    let api = ShiplineAPI(token: "t")
    let device = try #require(PushDeviceToken(hex: "0AFF10"))
    #expect(device.hex == "0aff10")
    #expect(PushDeviceToken(hex: "0afg") == nil)
    #expect(PushDeviceToken(hex: "abc") == nil)
    let start = PushDeviceToken(Data([0xc0, 0xde]))
    let registered = api.registerDevice(device, platform: .ios, environment: .production, liveActivityStartToken: start)
    #expect(String(decoding: try #require(registered.body), as: UTF8.self) == #"{"environment":"production","live_activity_start_token":"c0de","platform":"ios"}"#)
}

@Test func anActivityPushTokenIsFiledUnderItsActivityAndDevice() throws {
    let api = ShiplineAPI(token: "t")
    let registered = api.registerLiveActivity(key: "2026-12-08-1", device: PushDeviceToken(Data([0x0a, 0xff])), pushToken: PushDeviceToken(Data([0xbe, 0xef])))
    #expect(registered.method == .put)
    #expect(registered.url.absoluteString == "https://shipline.scowalt.com/v1/live-activities/2026-12-08-1/devices/0aff")
    #expect(String(decoding: try #require(registered.body), as: UTF8.self) == #"{"push_token":"beef"}"#)
}

@Test func pendingOrdersAndPromotedOrdersDecodeWithMerchantAndOrderURL() throws {
    let response = try Fixtures.decode(ShipmentsResponse.self, "api/pending-orders.json")
    #expect(response.unreadable == 0)
    #expect(response.shipments.count == 2)

    let pending = response.shipments[0]
    #expect(pending.isNotYetShipped)
    #expect(pending.carrier == nil)
    #expect(pending.trackingNumber == nil)
    #expect(pending.status == .ordered)
    #expect(pending.merchant == "B&H Photo")
    #expect(pending.sourceDisplayName == "B&H Photo")
    #expect(pending.orderURL?.host() == "www.bhphotovideo.com")
    #expect(pending.title == "Roland FP-10 Value Bundle Kit")
    #expect(pending.itemImages.count == 1)
    #expect(pending.latestEvent?.status == .ordered)

    let promoted = response.shipments[1]
    #expect(!promoted.isNotYetShipped)
    #expect(promoted.carrier == .ups)
    #expect(promoted.trackingNumber?.value == "1Z999AA10123456784")
    #expect(promoted.merchant == "B&H Photo")
    #expect(promoted.sourceDisplayName == "UPS")
    #expect(promoted.orderURL?.host() == "www.bhphotovideo.com")
    #expect(promoted.shipment.timeline.map(\.status) == [.inTransit, .ordered])
}

@Test func halfTrackedShipmentsAreRejectedAndNonHttpsOrderURLsAreDropped() throws {
    let body = """
    {"shipments":[
      {"id":"only-carrier","carrier":"ups","tracking_number":null,"label":"Bad","updated_at":"2026-12-20T00:00:00Z","events":[]},
      {"id":"only-number","carrier":null,"tracking_number":"1Z999AA10123456784","label":"Bad","updated_at":"2026-12-20T00:00:00Z","events":[]},
      {"id":"http-url","carrier":null,"tracking_number":null,"label":"Order","merchant":"Shop","order_url":"http://example.com/order","updated_at":"2026-12-20T00:00:00Z","events":[]}
    ]}
    """
    let response = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8)))
    #expect(response.unreadable == 2)
    #expect(response.shipments.map(\.id) == ["http-url"])
    #expect(response.shipments.first?.orderURL == nil)
}

@Test func addingAPendingOrderPostsItsContractBodyAndRequiresAnIdentifier() throws {
    let zone = TimeZone(identifier: "America/Chicago")!
    let estimateDay = try Date("2026-12-24T12:00:00-06:00", strategy: .iso8601)
    let orderedAt = try Date("2026-12-20T09:15:00-06:00", strategy: .iso8601)
    let image = URL(string: "https://static.bhphoto.com/fp10.jpg")!
    let orderURL = URL(string: "https://www.bhphotovideo.com/order/1000000001")!
    let request = try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(
        label: "  Roland FP-10  ",
        merchant: " B&H Photo ",
        orderID: " 1000000001 ",
        destination: "Home",
        estimate: .day(estimateDay),
        orderURL: orderURL,
        orderedAt: orderedAt,
        items: ["Roland FP-10 Value Bundle Kit (Black)"],
        itemImages: ["Roland FP-10 Value Bundle Kit (Black)": image],
        timeZone: zone
    ))
    #expect(request.method == .post)
    let data = try #require(request.body)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["carrier"] == nil)
    #expect(body["tracking_number"] == nil)
    #expect(body["label"] as? String == "Roland FP-10")
    #expect(body["merchant"] as? String == "B&H Photo")
    #expect(body["order_id"] as? String == "1000000001")
    #expect(body["destination"] as? String == "Home")
    #expect(body["estimated_delivery"] as? String == "2026-12-24")
    #expect(body["order_url"] as? String == orderURL.absoluteString)
    #expect(body["ordered_at"] as? String == "2026-12-20T09:15:00-06:00")
    #expect(body["items"] as? [String] == ["Roland FP-10 Value Bundle Kit (Black)"])
    #expect(body["item_images"] as? [String: String] == ["Roland FP-10 Value Bundle Kit (Black)": image.absoluteString])

    #expect(throws: ShiplineAPIError.invalidRequest("Add a label, store, or order number.")) {
        try ShiplineAPI(token: "t").addShipment(AddShipmentRequest(label: "   ", merchant: "", orderID: " "))
    }
}

@Test func attachingTrackingSendsPatchAndValidatesTheCarrier() throws {
    let api = ShiplineAPI(token: "t")
    let ups = try #require(TrackingNumber("1Z999AA10123456784"))
    let request = try api.attachTracking(shipmentID: "ord-1", carrier: .ups, trackingNumber: ups)
    #expect(request.method == .patch)
    #expect(request.url.absoluteString == "https://shipline.scowalt.com/v1/shipments/ord-1")
    #expect(String(decoding: try #require(request.body), as: UTF8.self) == #"{"carrier":"ups","tracking_number":"1Z999AA10123456784"}"#)

    let amazon = try #require(TrackingNumber("TBA000000000001"))
    let amazonRequest = try api.attachTracking(shipmentID: "ord-1", carrier: .amazon, trackingNumber: amazon)
    #expect(String(decoding: try #require(amazonRequest.body), as: UTF8.self) == #"{"carrier":"amazon","tracking_number":"TBA000000000001"}"#)

    let dhl = try #require(TrackingNumber("1234567890"))
    #expect(throws: ShiplineAPIError.invalidRequest("Shipline can't track DHL yet.")) {
        try api.attachTracking(shipmentID: "ord-1", carrier: .dhl, trackingNumber: dhl)
    }
}
