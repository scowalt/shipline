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
    let expected = try #require(response.shipments.first?.shipment.expectedDelivery)
    #expect(Calendar.current.dateComponents([.year, .month, .day], from: expected) == DateComponents(year: 2026, month: 12, day: 3))
}
