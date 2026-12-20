import Foundation
import ShiplineCore
import Testing

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
}

private let chicago = calendar("America/Chicago")
private let losAngeles = calendar("America/Los_Angeles")

private func at(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

private func shipment(_ title: String, _ status: DeliveryStatus, estimate: DeliveryEstimate? = nil, pickup: PickupInfo? = nil, at time: Date) -> TrackedShipment {
    let events = status == .awaitingCarrier ? [] : [TrackingEvent(occurredAt: time - 3_600, status: status, summary: "x")]
    return TrackedShipment(
        id: title,
        shipment: Shipment(trackingNumber: TrackingNumber("1Z0000000000000001")!, carrier: .ups, label: title, estimate: estimate, events: events),
        updatedAt: time,
        pickup: pickup
    )
}

private func board(_ shipments: [TrackedShipment], now: Date, calendar: Calendar = chicago) -> DeliveryBoard {
    DeliveryBoard(DeliverySnapshot(shipments: shipments, writtenAt: now), now: now, calendar: calendar)
}

@Test func theDemoDeliveriesLandTodayInPickupOrLater() throws {
    let thursdayMorning = try at("2026-12-10T09:20:00-06:00")
    let board = board(SampleShipments.all(now: thursdayMorning, calendar: chicago), now: thursdayMorning)

    #expect(board.today.map(\.title) == ["Anker USB-C charger", "Monitor arm"])
    #expect(board.today.map(\.note) == [.window("10 AM–1 PM"), .retry])
    #expect(board.pickup.map(\.title) == ["Library book return"])
    #expect(board.pickup.first?.note?.pin == "482913")
    #expect(board.later.map(\.title) == ["Running shoes", "Coffee beans", "Tallpine Tablet Floor Stand", "Desk lamp", "Etsy order"])
    #expect(board.later.map(\.note.text) == ["Fri", "Sat", "Sat", "Mon", "no date"])
    #expect(board.inlineText == "2 today · 1 pickup")
}

@Test func aPackageDueTomorrowMovesToTodayAtMidnight() throws {
    let friday = DeliveryEstimate.day(try at("2026-12-11T00:00:00-06:00"))
    let shoes = { (now: Date) in shipment("Running shoes", .inTransit, estimate: friday, at: now) }
    let lastSecondOfThursday = try at("2026-12-10T23:59:59-06:00")
    let midnight = try at("2026-12-11T00:00:00-06:00")

    let before = board([shoes(lastSecondOfThursday)], now: lastSecondOfThursday)
    #expect(before.today.isEmpty)
    #expect(before.later.map(\.note) == [.day("Fri")])

    let after = board([shoes(midnight)], now: midnight)
    #expect(after.today.map(\.note) == [.onTheWay])
    #expect(after.later.isEmpty)
}

@Test func todayIsTheDayInThePhonesTimeZone() throws {
    let lateEveningInLA = try DeliveryEstimate.window(DateInterval(start: at("2026-12-10T22:00:00-08:00"), end: at("2026-12-10T23:30:00-08:00")))
    let now = try at("2026-12-10T20:00:00-08:00")
    let charger = [shipment("Charger", .outForDelivery, estimate: lateEveningInLA, at: now)]

    #expect(board(charger, now: now, calendar: losAngeles).today.map(\.note) == [.window("10–11:30 PM")])
    #expect(board(charger, now: now, calendar: chicago).today.map(\.note) == [.window("12–1:30 AM")])

    let inTransit = [shipment("Charger", .inTransit, estimate: lateEveningInLA, at: now)]
    #expect(board(inTransit, now: now, calendar: losAngeles).today.map(\.title) == ["Charger"])
    #expect(board(inTransit, now: now, calendar: chicago).later.map(\.note) == [.day("Fri")])
}

@Test func aPassedWindowStillArrivesTodayWithoutTheWindow() throws {
    let afternoon = try DeliveryEstimate.window(DateInterval(start: at("2026-12-10T14:00:00-06:00"), end: at("2026-12-10T17:00:00-06:00")))
    let evening = try at("2026-12-10T18:00:00-06:00")
    let board = board([shipment("Charger", .outForDelivery, estimate: afternoon, at: evening)], now: evening)
    #expect(board.today.map(\.note) == [.onTheWay])
}

@Test func aMissedEstimateIsLateAndNoEstimateHasNoDate() throws {
    let now = try at("2026-12-10T09:00:00-06:00")
    let board = board([
        shipment("Lamp", .inTransit, estimate: .day(try at("2026-12-08T00:00:00-06:00")), at: now),
        shipment("Etsy order", .awaitingCarrier, at: now),
        shipment("Calendar", .preTransit, estimate: .day(try at("2026-12-22T00:00:00-06:00")), at: now),
    ], now: now)
    #expect(board.today.isEmpty)
    #expect(board.later.map(\.note) == [.late, .day("Dec 22"), .noDate])
}

@Test func anAttemptOrDelayDueTodayStaysInToday() throws {
    let now = try at("2026-12-10T09:00:00-06:00")
    let today = DeliveryEstimate.day(try at("2026-12-10T00:00:00-06:00"))
    let board = board([
        shipment("Monitor arm", .attemptFailed(reason: "No one available to sign"), estimate: today, at: now),
        shipment("Coffee beans", .exception(reason: "Weather delay"), estimate: today, at: now),
    ], now: now)
    #expect(board.today.map(\.note) == [.retry, .delayed])
    #expect(board.today.map(\.note.shortText) == ["Retry", "Delayed"])
}

@Test func aPickupKeepsItsPackageRoomAndPin() throws {
    let now = try at("2026-12-10T09:00:00-06:00")
    let room = PickupInfo(room: "Smart Package Room", location: "Lobby", pin: "482913", readyAt: now)
    let board = board([
        shipment("Book", .readyForPickup(at: now), pickup: room, at: now),
        shipment("Passport", .readyForPickup(at: now), at: now),
    ], now: now)
    #expect(board.pickup.map(\.note) == [room, nil])
    #expect(board.inlineText == "2 pickup")
}

@Test func theInlineLineNamesASingleDeliveryAndCountsMany() throws {
    let now = try at("2026-12-10T09:00:00-06:00")
    let day = { (text: String) in DeliveryEstimate.day(try! at(text)) }
    #expect(board([], now: now).isEmpty)
    #expect(board([], now: now).inlineText == "Nothing on the way")
    #expect(board([shipment("Running shoes", .inTransit, estimate: day("2026-12-11T00:00:00-06:00"), at: now)], now: now).inlineText == "Running shoes · Fri")
    #expect(board([shipment("Charger", .outForDelivery, at: now)], now: now).inlineText == "1 today")
    #expect(board([
        shipment("Shoes", .inTransit, estimate: day("2026-12-11T00:00:00-06:00"), at: now),
        shipment("Lamp", .inTransit, estimate: day("2026-12-14T00:00:00-06:00"), at: now),
    ], now: now).inlineText == "2 later · next Fri")
    #expect(board([shipment("Etsy order", .awaitingCarrier, at: now), shipment("Gift", .awaitingCarrier, at: now)], now: now).inlineText == "2 later")
}

@Test func aSnapshotWrittenBeforePickupsWereSharedStillReads() throws {
    let older = """
    {"writtenAt":"2026-12-10T15:00:00Z","deliveries":[{"id":"a","title":"Shoes","carrier":"ups","status":{"inTransit":{}}}]}
    """
    let snapshot = try DeliverySnapshot.decode(Data(older.utf8))
    #expect(snapshot.deliveries.map(\.title) == ["Shoes"])
    #expect(snapshot.deliveries.first?.pickup == nil)
}

@Test func pendingOrdersNeverAppearInTodayAndUndatedOnesStayOutOfWidgets() throws {
    let now = try at("2026-12-10T09:00:00-06:00")
    let today = DeliveryEstimate.day(try at("2026-12-10T00:00:00-06:00"))
    let yesterday = DeliveryEstimate.day(try at("2026-12-09T00:00:00-06:00"))
    let nextWeek = DeliveryEstimate.day(try at("2026-12-12T00:00:00-06:00"))
    let orderedDueToday = TrackedShipment(
        id: "o1",
        shipment: Shipment(tracking: .notYetShipped, label: "Stand", estimate: today),
        updatedAt: now,
        merchant: "Amazon"
    )
    let orderedOverdue = TrackedShipment(
        id: "o2",
        shipment: Shipment(tracking: .notYetShipped, label: "Cable", estimate: yesterday),
        updatedAt: now,
        merchant: "B&H Photo"
    )
    let orderedLater = TrackedShipment(
        id: "o3",
        shipment: Shipment(tracking: .notYetShipped, label: "Keyboard", estimate: nextWeek),
        updatedAt: now,
        merchant: "Apple"
    )
    let orderedUndated = TrackedShipment(
        id: "o4",
        shipment: Shipment(tracking: .notYetShipped, label: "Piano"),
        updatedAt: now,
        merchant: "B&H Photo"
    )

    let snapshot = DeliverySnapshot(shipments: [orderedDueToday, orderedOverdue, orderedLater, orderedUndated], writtenAt: now)
    #expect(snapshot.deliveries.map(\.id) == ["o2", "o1", "o3"])

    let result = DeliveryBoard(snapshot, now: now, calendar: chicago)
    #expect(result.today.isEmpty)
    #expect(result.pickup.isEmpty)
    #expect(result.later.map(\.id) == ["o2", "o1", "o3"])
    #expect(result.later.map(\.note) == [.late, .day("Thu"), .day("Sat")])
    #expect(result.later.map(\.sourceDisplayName) == ["B&H Photo", "Amazon", "Apple"])
}
