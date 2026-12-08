import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private func at(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2026) -> Date {
    chicago.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func window(_ month: Int, _ day: Int, from start: (Int, Int), to end: (Int, Int)) -> DeliveryEstimate {
    .window(DateInterval(start: at(month, day, start.0, start.1), end: at(month, day, end.0, end.1)))
}

private let tuesday = at(12, 8, 9, 0)

private func trackPage(_ name: String) throws -> String {
    try String(contentsOf: Fixtures.directory.appending(path: "amazon/\(name).html"), encoding: .utf8)
}

private func estimate(_ headline: String, now: Date = tuesday) -> DeliveryEstimate? {
    AmazonOrders.estimate(from: headline, now: now, calendar: chicago)
}

@Test func aDeliveryWindowFollowsTheDayItNames() {
    #expect(estimate("Arriving today 7 AM – 11 AM") == window(12, 8, from: (7, 0), to: (11, 0)))
    #expect(estimate("Arriving tomorrow 3 PM – 7 PM") == window(12, 9, from: (15, 0), to: (19, 0)))
    #expect(estimate("Arriving Thursday 10:30 AM - 2 PM") == window(12, 10, from: (10, 30), to: (14, 0)))
    #expect(estimate("Arriving December 12 8 AM – 12 PM") == window(12, 12, from: (8, 0), to: (12, 0)))
    #expect(estimate("Now arriving today 12 PM – 4:15 PM") == window(12, 8, from: (12, 0), to: (16, 15)))
}

@Test func aHeadlineWithoutAWindowIsJustADay() {
    #expect(estimate("Arriving today") == .day(at(12, 8)))
    #expect(estimate("Arriving today by 10 PM") == .day(at(12, 8)))
    #expect(estimate("Arriving December 12") == .day(at(12, 12)))
    #expect(estimate("Arriving today 11 PM – 1 AM") == .day(at(12, 8)))
    #expect(estimate("Delivered today 7 AM – 11 AM") == nil)
}

@Test func theWindowDayIsItsStart() {
    #expect(window(12, 8, from: (15, 0), to: (19, 0)).day == at(12, 8, 15))
    #expect(DeliveryEstimate.day(at(12, 8)).day == at(12, 8))
}

@Test func aGroceryDeliveryListsEverySixItemsWithPicturesAndItsWindow() throws {
    let package = AmazonOrders.package(inTrackPage: try trackPage("track-grocery-window"), now: tuesday, calendar: chicago)
    #expect(package.headline == "Arriving today 7 AM – 11 AM")
    #expect(package.estimate == window(12, 8, from: (7, 0), to: (11, 0)))
    #expect(package.milestone == .shipped)
    #expect(package.status == .inTransit)
    #expect(package.carrier == .amazon)
    #expect(package.trackingNumber?.value == "5B7Q2T526FIXTURE0001")
    #expect(package.titles == [
        "Banana Bunch (4-5 Count)",
        "Amazon Grocery, Tropical Fruit Mix, 16 Oz, Frozen (Previously Happy Belly, Packaging May Vary)",
        "Bob's Red Mill Steel Cut Oats, 24oz",
        "Amazon Grocery, Distilled Water, 1 Gallon",
        "Amazon Grocery, Chicken Thighs Value Pack, Boneless Skinless, 100% Natural, Weight Varies",
        "Amazon Saver, Sliced Oven Roasted Turkey Breast, 16 Oz",
    ])
    #expect(Set(package.images.keys) == Set(package.titles))
    #expect(package.images.values.allSatisfy { $0.scheme == "https" })
    #expect(package.images["Banana Bunch (4-5 Count)"]?.lastPathComponent == "61nAPWWeGLL._SS568_.jpg")
}

@Test func aShippedPackageWithTwoItemsHasItsEventsAndWindow() throws {
    let package = AmazonOrders.package(inTrackPage: try trackPage("track-window-events"), now: tuesday, calendar: chicago)
    #expect(package.headline == "Arriving today 3 PM – 7 PM")
    #expect(package.estimate == window(12, 8, from: (15, 0), to: (19, 0)))
    #expect(package.trackingNumber?.value == "TBA000000000011")
    #expect(package.events.map(\.summary).first == "Package being processed at carrier facility.")
    #expect(package.titles == ["Amazon Essentials Cotton Swabs, 500 Count (Previously Amazon Basics)", "Amazon Grocery, Enriched White Long Grain Rice, 5 Lb"])
    #expect(package.images.count == 2)
    #expect(AmazonOrders.label(for: package.titles) == "Amazon Essentials Cotton Swabs + 1 more")
}

private func body(_ update: DeviceUpdate) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
}

@Test func aWindowTravelsAsADayAndItsTwoEnds() throws {
    let update = DeviceUpdate(status: .inTransit, estimate: window(12, 8, from: (7, 0), to: (11, 0)), events: [], timeZone: chicago.timeZone)
    let sent = try body(update)
    #expect(sent["estimated_delivery"] as? String == "2026-12-08")
    let sentWindow = try #require(sent["estimated_window"] as? [String: String])
    #expect(sentWindow == ["start": "2026-12-08T07:00:00-06:00", "end": "2026-12-08T11:00:00-06:00"])
}

@Test func aDayWithoutAWindowSendsNoWindow() throws {
    let sent = try body(DeviceUpdate(status: .inTransit, estimate: .day(at(12, 8)), events: [], timeZone: chicago.timeZone))
    #expect(sent["estimated_delivery"] as? String == "2026-12-08")
    #expect(sent["estimated_window"] == nil)
    let none = try body(DeviceUpdate(status: .inTransit, estimate: nil, events: [], timeZone: chicago.timeZone))
    #expect(none["estimated_delivery"] == nil)
    #expect(none["estimated_window"] == nil)
}

private func listed(_ extra: String) throws -> TrackedShipment {
    let json = #"{"id":"s","carrier":"amazon","tracking_number":"TBA000000000011","label":null,"status":"InTransit","updated_at":"2026-12-08T12:00:00Z","events":[]"# + extra + "}"
    return try JSONDecoder().decode(TrackedShipment.self, from: Data(json.utf8))
}

@Test func aListedShipmentReadsItsWindowAndFallsBackToItsDay() throws {
    let both = try listed(#","estimated_delivery":"2026-12-08","estimated_window":{"start":"2026-12-08T07:00:00-06:00","end":"2026-12-08T11:00:00-06:00"}"#)
    #expect(both.shipment.estimate == window(12, 8, from: (7, 0), to: (11, 0)))
    let dayOnly = try listed(#","estimated_delivery":"2026-12-08","estimated_window":null"#)
    #expect(dayOnly.shipment.estimate == .day(WireDays.start(2026, 12, 8)))
    let broken = try listed(#","estimated_delivery":"2026-12-08","estimated_window":{"start":"2026-12-08T11:00:00-06:00","end":"2026-12-08T07:00:00-06:00"}"#)
    #expect(broken.shipment.estimate == .day(WireDays.start(2026, 12, 8)))
    #expect(try listed("").shipment.estimate == nil)
}

private enum WireDays {
    static func start(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
