import Foundation
import ShiplineCore
import Testing

private struct Vectors: Decodable, Sendable {
    struct Case: Decodable, Sendable {
        var name: String
        var view: View
    }

    struct View: Decodable, Sendable {
        var hero: String
        var lines: [[String]]
        var footer: String?
        var compact: [String]?
        var delivered: String
        var more: String?
    }

    var zone: String
    var cases: [Case]
}

private let vectorFile = "api/live-activity-content.json"
private let vectors = try! Fixtures.decode(Vectors.self, vectorFile)

private func content(_ name: String) throws -> DeliveryDay {
    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: Fixtures.directory.appending(path: vectorFile))) as? [String: Any]
    let cases = file?["cases"] as? [[String: Any]] ?? []
    let vector = try #require(cases.first { $0["name"] as? String == name }?["content"])
    return try JSONDecoder().decode(DeliveryDay.self, from: JSONSerialization.data(withJSONObject: vector))
}

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
}

private func toneName(_ tone: DeliveryDay.Tone) -> String {
    switch tone {
    case .out: "out"
    case .quiet: "quiet"
    case .done: "done"
    case .problem: "problem"
    }
}

private func heroName(_ hero: DeliveryDay.Hero) -> String {
    switch hero {
    case .out(let count): "\(count)"
    case .allDelivered: "allDelivered"
    case .stopped: "stopped"
    }
}

@Test(arguments: vectors.cases.map(\.name))
func theAppShowsWhatTheWorkerSends(name: String) throws {
    let vector = try #require(vectors.cases.first { $0.name == name })
    let day = try content(name)
    let zone = calendar(vectors.zone)

    #expect(heroName(day.hero) == vector.view.hero)
    #expect(day.lines(calendar: zone).map { [$0.detail.text, $0.title, toneName($0.detail.tone)] } == vector.view.lines)
    #expect(day.footer(calendar: zone) == vector.view.footer)
    #expect(day.compactTrailing(calendar: zone).map { [$0.text, toneName($0.tone)] } == vector.view.compact)
    #expect(day.deliveredText == vector.view.delivered)
    #expect(day.moreText == vector.view.more)
}

@Test(arguments: vectors.cases.map(\.name))
func theContentStateSurvivesActivityKitsCoding(name: String) throws {
    let day = try content(name)
    #expect(try JSONDecoder().decode(DeliveryDay.self, from: JSONEncoder().encode(day)) == day)
}

private func shipment(_ id: String, _ status: DeliveryStatus) -> TrackedShipment {
    let at = Date(timeIntervalSince1970: 1_764_795_000)
    return TrackedShipment(
        id: id,
        shipment: Shipment(trackingNumber: TrackingNumber("9400100000000000000001")!, carrier: .usps, events: [TrackingEvent(occurredAt: at, status: status, summary: "x")]),
        updatedAt: at
    )
}

@Test func theAppEndsAnActivityOnlyWhenEveryPackageIsSettled() throws {
    let threeOut = try content("three-usps")
    let ids = threeOut.packages.map(\.id)
    let landedAt = Date(timeIntervalSince1970: 1_764_795_000)
    let allIn = ids.map { shipment($0, .delivered(at: landedAt)) }
    let finished = threeOut.finished(by: allIn)
    #expect(finished?.hero == .allDelivered)
    #expect(finished?.out == 0)
    #expect(finished?.delivered == 3)
    #expect(finished?.packages.map(\.phase) == Array(repeating: .delivered(at: 1_764_795_000), count: 3))

    #expect(threeOut.finished(by: [shipment(ids[0], .delivered(at: landedAt)), shipment(ids[1], .outForDelivery), shipment(ids[2], .delivered(at: landedAt))]) == nil)
    #expect(threeOut.finished(by: Array(allIn.prefix(2))) == nil)
    #expect(threeOut.finished(by: [shipment(ids[0], .attemptFailed(reason: "x")), shipment(ids[1], .exception(reason: "x")), shipment(ids[2], .readyForPickup(at: landedAt))])?.hero == .stopped)
}

@Test func theDemoScenesCoverOneTwoAndThreePackagesAndALandedDay() {
    let now = Date(timeIntervalSince1970: 1_765_206_000)
    let zone = calendar("America/New_York")
    #expect(SampleDeliveryDays.scenes(in: ["-demo", "-live-activity", "one,three,landed,bogus"]) == [.one, .three, .landed])
    #expect(SampleDeliveryDays.scenes(in: ["-demo"]).isEmpty)
    #expect(SampleDeliveryDays.day(.one, now: now, calendar: zone).hero == .out(1))
    #expect(SampleDeliveryDays.day(.two, now: now, calendar: zone).hero == .out(2))
    #expect(SampleDeliveryDays.day(.three, now: now, calendar: zone).hero == .out(3))
    #expect(SampleDeliveryDays.day(.landing, now: now, calendar: zone).lines(calendar: zone).map(\.detail.tone) == [.out, .out, .done])
    #expect(SampleDeliveryDays.day(.landed, now: now, calendar: zone).hero == .allDelivered)
    #expect(SampleDeliveryDays.day(.late, now: now, calendar: zone).hero == .out(3))
    #expect(SampleDeliveryDays.day(.late, now: now, calendar: zone).lines(calendar: zone).map(\.detail.tone) == [.problem, .problem, .quiet])
}
