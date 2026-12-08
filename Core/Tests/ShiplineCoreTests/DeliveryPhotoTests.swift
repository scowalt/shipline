import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private let tuesday = chicago.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 13))!
private let order = "000-0000000-0000003"
private let number = TrackingNumber("5B7Q2T526FIXTURE0002")!
private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])

private func deliveredPage() throws -> AmazonPackage {
    let html = try String(contentsOf: Fixtures.directory.appending(path: "amazon/track-delivered-photo.html"), encoding: .utf8)
    return AmazonOrders.package(inTrackPage: html, now: tuesday, calendar: chicago)
}

private func card(_ headline: String, package index: Int, shipment: String = "Fixture04") -> AmazonDelivery {
    AmazonDelivery(orderID: order, headline: headline, titles: [], trackURL: URL(string: "https://www.amazon.com/progress-tracker/package?orderId=\(order)&shipmentId=\(shipment)&packageIndex=\(index)")!)
}

private func groceries(photo: Bool) -> TrackedShipment {
    TrackedShipment(id: "g", shipment: Shipment(trackingNumber: number, carrier: .amazon, label: nil, events: []), updatedAt: tuesday, orderIDs: [order], hasDeliveryPhoto: photo)
}

@Test func aDeliveredTrackPageNamesItsDeliveryPhoto() throws {
    let package = try deliveredPage()
    #expect(package.trackingNumber == number)
    #expect(package.carrier == .amazon)
    guard case .delivered = package.status else {
        Issue.record("expected a delivered package, got \(package.status)")
        return
    }
    let photo = try #require(package.deliveryPhoto)
    #expect(photo.host() == "us-prod-temp.s3.amazonaws.com")
    #expect(photo.path() == "/imageId-00000000-0000-0000-0000-000000000001")
    #expect(photo.query()?.contains("X-Amz-Signature=") == true)
}

@Test func theDesktopTrackPageNamesTheSamePhoto() {
    let html = #"""
    <span data-action="pt-delivery-card-pod-popup"><img alt="" src="https://us-prod-temp.s3.amazonaws.com/imageId-1?X-Amz-Expires=259200&amp;X-Amz-Signature=a" class="photo-on-delivery-img-thumb"></span>
    <img alt="" src="https://images-na.ssl-images-amazon.com/images/G/01/x-locale/common/grey-pixel.gif" class="photo-on-delivery-img a-lazy-loaded" data-src="https://us-prod-temp.s3.amazonaws.com/imageId-1?X-Amz-Expires=259200&amp;X-Amz-Signature=a">
    """#
    #expect(AmazonOrders.package(inTrackPage: html).deliveryPhoto?.absoluteString == "https://us-prod-temp.s3.amazonaws.com/imageId-1?X-Amz-Expires=259200&X-Amz-Signature=a")
}

@Test func aPackageOnItsWayHasNoDeliveryPhoto() throws {
    let html = try String(contentsOf: Fixtures.directory.appending(path: "amazon/track-grocery-window.html"), encoding: .utf8)
    #expect(AmazonOrders.package(inTrackPage: html, now: tuesday, calendar: chicago).deliveryPhoto == nil)
}

@Test func syncRevisitsAJustDeliveredPackageOnceUntilItHasAPhoto() {
    let cards = [card("Arriving today 3 PM – 7 PM", package: 0, shipment: "Other")] + (0..<4).map { card("Delivered today", package: $0) } + [card("Delivered December 1", package: 9, shipment: "Old")]
    let due = AmazonSync.due(cards, existing: [groceries(photo: false)])
    #expect(due.map(\.packageKey) == ["\(order)/Other", "\(order)/Fixture04"])
    #expect(AmazonSync.due(cards, existing: [groceries(photo: true)]).map(\.packageKey) == ["\(order)/Other"])
    #expect(AmazonSync.due(cards, existing: []).map(\.packageKey) == ["\(order)/Other"])
}

@Test func thePhoneFetchesAPhotoOnlyWhenShiplineHasNone() throws {
    let package = try deliveredPage()
    #expect(AmazonSync.photoToFetch(for: package, existing: [groceries(photo: false)]) == package.deliveryPhoto)
    #expect(AmazonSync.photoToFetch(for: package, existing: []) == package.deliveryPhoto)
    #expect(AmazonSync.photoToFetch(for: package, existing: [groceries(photo: true)]) == nil)
}

@Test func theDeliveryPhotoTravelsWithTheDeviceUpdate() throws {
    let package = try deliveredPage()
    let photo = try #require(DeliveryPhoto(data: jpeg))
    guard case .report(let id, _, let update) = AmazonSync.step(for: package, delivery: card("Delivered today", package: 0), existing: [groceries(photo: false)], photo: photo, timeZone: chicago.timeZone) else {
        Issue.record("expected an Amazon report")
        return
    }
    #expect(id == "g")
    let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any]
    let wire = body?["delivery_photo"] as? [String: String]
    #expect(wire == ["content_type": "image/jpeg", "data": jpeg.base64EncodedString()])
    let quiet = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DeviceUpdate(status: .inTransit, estimate: nil, events: []))) as? [String: Any]
    #expect(quiet?["delivery_photo"] == nil)
}

@Test func onlyPictureBytesMakeADeliveryPhoto() {
    #expect(DeliveryPhoto(data: jpeg)?.contentType == "image/jpeg")
    #expect(DeliveryPhoto(data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]))?.contentType == "image/png")
    #expect(DeliveryPhoto(data: Data("<html>AccessDenied</html>".utf8)) == nil)
    #expect(DeliveryPhoto(data: Data()) == nil)
    #expect(DeliveryPhoto(data: jpeg + Data(count: DeliveryPhoto.maxBytes)) == nil)
}

@Test func theAppReadsWhetherAShipmentHasAPhotoAndFetchesIt() throws {
    let listed = #"{"id":"g","carrier":"amazon","tracking_number":"5B7Q2T526FIXTURE0002","label":null,"status":"Delivered","updated_at":"2026-12-08T00:00:00Z","events":[],"has_delivery_photo":true}"#
    #expect(try JSONDecoder().decode(TrackedShipment.self, from: Data(listed.utf8)).hasDeliveryPhoto)
    let older = #"{"id":"g","carrier":"amazon","tracking_number":"5B7Q2T526FIXTURE0002","label":null,"status":"Delivered","updated_at":"2026-12-08T00:00:00Z","events":[]}"#
    #expect(try !JSONDecoder().decode(TrackedShipment.self, from: Data(older.utf8)).hasDeliveryPhoto)
    let request = ShiplineAPI(token: "t").deliveryPhoto(shipmentID: "g")
    #expect(request.method == .get)
    #expect(request.url.absoluteString == "https://shipline.scowalt.com/v1/shipments/g/photo")
    let reply = HTTPResponse(status: 200, body: Data(#"{"content_type":"image/jpeg","data":"\#(jpeg.base64EncodedString())"}"#.utf8))
    #expect(try ShiplineAPI.decode(DeliveryPhoto.self, from: reply).data == jpeg)
}
