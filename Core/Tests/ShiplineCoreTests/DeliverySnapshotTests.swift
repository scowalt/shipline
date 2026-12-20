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
    case ordered, awaitingCarrier, preTransit, inTransit, outForDelivery, readyForPickup, delivered, attemptFailed, exception, returnedToSender

    init(_ status: DeliveryStatus) {
        switch status {
        case .ordered: self = .ordered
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
        "Tallpine Tablet Floor Stand",
        "Desk lamp",
        "Etsy order",
    ])
    #expect(!snapshot.deliveries.contains { $0.id == "demo_ordered" })
    #expect(snapshot.deliveries.first?.carrier == .amazon)
    #expect(snapshot.deliveries.first?.status == .outForDelivery)
    let datedOrdered = snapshot.deliveries.first { $0.id == "demo_ordered_dated" }
    #expect(datedOrdered?.carrier == nil)
    #expect(datedOrdered?.merchant == "Amazon")
    #expect(datedOrdered?.sourceDisplayName == "Amazon")
}

@Test func theSnapshotSurvivesTheAppGroupFile() throws {
    let snapshot = DeliverySnapshot(shipments: SampleShipments.all(now: now, calendar: chicago), writtenAt: now)
    let data = try snapshot.encoded()
    #expect(try DeliverySnapshot.decode(data) == snapshot)
}

@Test func anEmptySnapshotSurvivesTheAppGroupFile() throws {
    let snapshot = DeliverySnapshot(shipments: [], writtenAt: now)
    let data = try snapshot.encoded()
    #expect(try DeliverySnapshot.decode(data).deliveries.isEmpty)
}
