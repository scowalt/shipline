import Foundation
import ShiplineCore
import Testing

@Test func foregroundPolicyUsesSixtySecondMaxAge() {
    #expect(RefreshPolicy.foreground.maxAge == 60)
}

@Test func neverRefreshedIsStale() {
    #expect(RefreshPolicy.foreground.isStale(lastRefreshed: nil, now: Date(timeIntervalSince1970: 1_000)))
}

@Test func withinMaxAgeIsFresh() {
    let refreshed = Date(timeIntervalSince1970: 1_000)
    #expect(!RefreshPolicy.foreground.isStale(lastRefreshed: refreshed, now: refreshed.addingTimeInterval(0)))
    #expect(!RefreshPolicy.foreground.isStale(lastRefreshed: refreshed, now: refreshed.addingTimeInterval(59)))
}

@Test func atAndPastMaxAgeIsStale() {
    let refreshed = Date(timeIntervalSince1970: 1_000)
    #expect(RefreshPolicy.foreground.isStale(lastRefreshed: refreshed, now: refreshed.addingTimeInterval(60)))
    #expect(RefreshPolicy.foreground.isStale(lastRefreshed: refreshed, now: refreshed.addingTimeInterval(61)))
}

@Test func backwardClockIsStale() {
    let refreshed = Date(timeIntervalSince1970: 1_000)
    #expect(RefreshPolicy.foreground.isStale(lastRefreshed: refreshed, now: refreshed.addingTimeInterval(-1)))
}
