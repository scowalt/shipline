import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private func at(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

@Test func daysCountCalendarDaysFromTodayNotHours() throws {
    let lateMonday = try at("2026-11-30T23:30:00-06:00")
    let earlyWednesday = try at("2026-12-02T00:10:00-06:00")
    #expect(Arrival(status: .inTransit, expected: earlyWednesday, now: lateMonday, calendar: chicago) == .inDays(2))
    #expect(Arrival(status: .inTransit, expected: lateMonday, now: lateMonday, calendar: chicago) == .inDays(0))
}

@Test func aPassedEstimateIsOverdue() throws {
    #expect(Arrival(status: .inTransit, expected: try at("2026-11-28T12:00:00-06:00"), now: try at("2026-11-30T09:00:00-06:00"), calendar: chicago) == .overdue)
}

@Test func outForDeliveryArrivesTodayAndDeliveredNeedsNoCount() throws {
    let now = try at("2026-11-30T09:00:00-06:00")
    #expect(Arrival(status: .outForDelivery, expected: nil, now: now, calendar: chicago) == .inDays(0))
    #expect(Arrival(status: .delivered(at: now), expected: now + 86_400, now: now, calendar: chicago) == .delivered)
    #expect(Arrival(status: .inTransit, expected: nil, now: now, calendar: chicago) == .unknown)
    #expect(Arrival(status: .returnedToSender, expected: now, now: now, calendar: chicago) == .unknown)
}

@Test func theEstimatedDeliveryDayIsRead() throws {
    let body = """
    {"shipments":[{"id":"a","carrier":"ups","tracking_number":"1Z0000000000000001","label":null,"updated_at":"2026-11-30T12:00:00Z",
      "estimated_delivery":"2026-12-03","events":[]}]}
    """
    let response = try ShiplineAPI.decode(ShipmentsResponse.self, from: HTTPResponse(status: 200, body: Data(body.utf8)))
    let expected = try #require(response.shipments.first?.shipment.estimate?.day)
    #expect(Calendar.current.dateComponents([.year, .month, .day], from: expected) == DateComponents(year: 2026, month: 12, day: 3))
}

private func window(_ start: String, _ end: String) throws -> DeliveryEstimate {
    .window(DateInterval(start: try at(start), end: try at(end)))
}

@Test func windowsReadLikeAmazonsHeadline() throws {
    #expect(try window("2026-12-08T07:00:00-06:00", "2026-12-08T11:00:00-06:00").windowText(calendar: chicago) == "7–11 AM")
    #expect(try window("2026-12-08T15:00:00-06:00", "2026-12-08T19:00:00-06:00").windowText(calendar: chicago) == "3–7 PM")
    #expect(try window("2026-12-08T10:00:00-06:00", "2026-12-08T14:00:00-06:00").windowText(calendar: chicago) == "10 AM–2 PM")
    #expect(try window("2026-12-08T07:30:00-06:00", "2026-12-08T09:05:00-06:00").windowText(calendar: chicago) == "7:30–9:05 AM")
    #expect(try window("2026-12-08T11:00:00-06:00", "2026-12-08T12:00:00-06:00").windowText(calendar: chicago) == "11 AM–12 PM")
    #expect(DeliveryEstimate.day(try at("2026-12-08T00:00:00-06:00")).windowText(calendar: chicago) == nil)
}

@Test func onlyAPackageOnItsWayShowsItsWindow() throws {
    let estimate = try window("2026-12-08T07:00:00-06:00", "2026-12-08T11:00:00-06:00")
    let shipment = { (status: DeliveryStatus) in
        TrackedShipment(id: "1", shipment: Shipment(trackingNumber: TrackingNumber("TBA000000000001")!, carrier: .amazon, estimate: estimate, events: [TrackingEvent(occurredAt: try! at("2026-12-08T06:00:00-06:00"), status: status, summary: "x")]), updatedAt: .now)
    }
    let morning = try at("2026-12-08T08:00:00-06:00")
    #expect(shipment(.inTransit).deliveryWindow(now: morning, calendar: chicago) == "7–11 AM")
    #expect(shipment(.outForDelivery).deliveryWindow(now: morning, calendar: chicago) == "7–11 AM")
    #expect(TrackedShipment(id: "p", shipment: Shipment(tracking: .notYetShipped, estimate: estimate), updatedAt: .now).upcomingEstimate == estimate)
    #expect(shipment(.ordered).upcomingEstimate == estimate)
    #expect(shipment(.delivered(at: morning)).deliveryWindow(now: morning, calendar: chicago) == nil)
    #expect(shipment(.readyForPickup(at: morning)).deliveryWindow(now: morning, calendar: chicago) == nil)
    #expect(shipment(.readyForPickup(at: morning)).upcomingEstimate == nil)
    #expect(shipment(.attemptFailed(reason: "No access")).deliveryWindow(now: morning, calendar: chicago) == nil)
}

@Test func aWindowThatHasPassedIsNoLongerShown() throws {
    let estimate = try window("2026-12-07T07:00:00-06:00", "2026-12-07T11:00:00-06:00")
    let shipment = TrackedShipment(id: "1", shipment: Shipment(trackingNumber: TrackingNumber("TBA000000000001")!, carrier: .amazon, estimate: estimate, events: [TrackingEvent(occurredAt: try at("2026-12-07T06:00:00-06:00"), status: .inTransit, summary: "x")]), updatedAt: .now)
    #expect(shipment.deliveryWindow(now: try at("2026-12-08T08:00:00-06:00"), calendar: chicago) == nil)
    #expect(shipment.deliveryWindow(now: try at("2026-12-07T10:00:00-06:00"), calendar: chicago) == "7–11 AM")
}
