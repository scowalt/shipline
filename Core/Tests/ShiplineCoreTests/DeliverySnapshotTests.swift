import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private let now = try! Date("2026-12-10T09:20:00-06:00", strategy: .iso8601)

private enum StatusKind: CaseIterable {
    case awaitingCarrier, preTransit, inTransit, outForDelivery, readyForPickup, delivered, attemptFailed, exception, returnedToSender

    init(_ status: DeliveryStatus) {
        switch status {
        case .awaitingCarrier: self = .awaitingCarrier
        case .preTransit: self = .preTransit
        case .inTransit: self = .inTransit
        case .outForDelivery: self = .outForDelivery
        case .readyForPickup: self = .readyForPickup
        case .delivered: self = .delivered
        case .attemptFailed: self = .attemptFailed
        case .exception: self = .exception
        case .returnedToSender: self = .returnedToSender
        }
    }
}

@Test func theSamplesCoverEveryStatus() {
    let samples = SampleShipments.all(now: now, calendar: chicago)
    #expect(Set(samples.map { StatusKind($0.status) }) == Set(StatusKind.allCases))
    #expect(samples.contains { $0.isArchived })
}

@Test func theSnapshotListsOnlyDeliveriesStillOnTheirWayNextFirst() {
    let snapshot = DeliverySnapshot(shipments: SampleShipments.all(now: now, calendar: chicago), writtenAt: now)
    #expect(snapshot.deliveries.map(\.title) == [
        "Anker USB-C charger",
        "Library book return",
        "Monitor arm",
        "Running shoes",
        "Coffee beans",
        "Desk lamp",
        "Etsy order",
    ])
    #expect(snapshot.next?.carrier == .amazon)
    #expect(snapshot.next?.status == .outForDelivery)
}

@Test func theSnapshotSurvivesTheAppGroupFile() throws {
    let snapshot = DeliverySnapshot(shipments: SampleShipments.all(now: now, calendar: chicago), writtenAt: now)
    let data = try snapshot.encoded()
    #expect(try DeliverySnapshot.decode(data) == snapshot)
}

@Test func anEmptySnapshotHasNoNextDelivery() throws {
    let snapshot = DeliverySnapshot(shipments: [], writtenAt: now)
    #expect(snapshot.next == nil)
    let data = try snapshot.encoded()
    #expect(try DeliverySnapshot.decode(data).deliveries.isEmpty)
}

@Test func theNextDeliveryCountsDaysFromTheWidgetsClock() throws {
    let snapshot = DeliverySnapshot(shipments: SampleShipments.all(now: now, calendar: chicago), writtenAt: now)
    let shoes = try #require(snapshot.deliveries.first { $0.title == "Running shoes" })
    #expect(shoes.arrival(now: now, calendar: chicago).phrase == "Tomorrow")
    #expect(shoes.arrival(now: now + 86_400, calendar: chicago).phrase == "Today")
    #expect(shoes.arrival(now: now + 2 * 86_400, calendar: chicago).phrase == "Late")
}

@Test func everyArrivalHasAPhraseExceptAnUnknownOne() {
    #expect(Arrival.inDays(0).phrase == "Today")
    #expect(Arrival.inDays(1).phrase == "Tomorrow")
    #expect(Arrival.inDays(4).phrase == "In 4 days")
    #expect(Arrival.readyForPickup.phrase == "Ready for pickup")
    #expect(Arrival.delivered.phrase == "Delivered")
    #expect(Arrival.overdue.phrase == "Late")
    #expect(Arrival.unknown.phrase == nil)
}
