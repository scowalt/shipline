import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private let english = Locale(identifier: "en_US")

private func at(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

private func notice(updated: String, now: String, failure: ShiplineAPIError = .offline) throws -> StaleNotice? {
    DeliveryListState.known(asOf: try at(updated), failure: failure)
        .notice(now: try at(now), calendar: chicago, locale: english)
}

@Test func aFailedRefreshWithNothingKnownIsUnavailable() {
    #expect(DeliveryListState.loading.failed(.offline) == .unavailable(.offline))
    #expect(DeliveryListState.unavailable(.offline).failed(.unauthorized) == .unavailable(.unauthorized))
    #expect(DeliveryListState.unavailable(.offline).asOf == nil)
}

@Test func aFailedRefreshKeepsWhenTheListWasLastGood() throws {
    let morning = try at("2026-12-10T09:00:00-06:00")
    let failed = DeliveryListState.loading.refreshed(at: morning).failed(.offline)
    #expect(failed == .known(asOf: morning, failure: .offline))
    #expect(failed.failed(.server(status: 502)) == .known(asOf: morning, failure: .server(status: 502)))
    #expect(failed.asOf == morning)
}

@Test func aSuccessfulRefreshClearsTheFailure() throws {
    let noon = try at("2026-12-10T12:00:00-06:00")
    for state in [DeliveryListState.loading, .unavailable(.offline), .known(asOf: noon - 3_600, failure: .offline)] {
        #expect(state.refreshed(at: noon) == .known(asOf: noon, failure: nil))
    }
}

@Test func aWorkingListHasNoNotice() throws {
    let now = try at("2026-12-10T12:00:00-06:00")
    for state in [DeliveryListState.loading, .unavailable(.offline), .known(asOf: now - 86_400, failure: nil)] {
        #expect(state.notice(now: now, calendar: chicago, locale: english) == nil)
    }
}

@Test func theNoticeNamesBeingOfflineApartFromOtherFailures() throws {
    let updated = "2026-12-10T14:41:00-06:00"
    let now = "2026-12-10T15:00:00-06:00"
    #expect(try notice(updated: updated, now: now) == StaleNotice(reason: .offline, updated: "Updated 2:41\u{202F}PM"))
    for failure in [ShiplineAPIError.server(status: 502), .unauthorized, .undecodable, .transport("TLS failed")] {
        #expect(try notice(updated: updated, now: now, failure: failure) == StaleNotice(reason: .refreshFailed, updated: "Updated 2:41\u{202F}PM"))
    }
}

@Test func theNoticeSaysMoreOfTheDateTheOlderTheListIs() throws {
    let now = "2026-12-10T00:10:00-06:00"
    #expect(try notice(updated: "2026-12-10T00:05:00-06:00", now: now) == StaleNotice(reason: .offline, updated: "Updated 12:05\u{202F}AM"))
    #expect(try notice(updated: "2026-12-09T23:50:00-06:00", now: now) == StaleNotice(reason: .offline, updated: "Updated Wed 11:50\u{202F}PM"))
    #expect(try notice(updated: "2026-12-04T08:00:00-06:00", now: now) == StaleNotice(reason: .offline, updated: "Updated Fri 8:00\u{202F}AM"))
    #expect(try notice(updated: "2026-12-03T23:50:00-06:00", now: now) == StaleNotice(reason: .offline, updated: "Updated Dec 3"))
    #expect(try notice(updated: "2026-11-20T08:00:00-06:00", now: now) == StaleNotice(reason: .offline, updated: "Updated Nov 20"))
}
