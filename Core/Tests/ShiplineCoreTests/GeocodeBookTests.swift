import Foundation
import ShiplineCore
import Testing

private let edison = GeocodeQuery(address: "Edison, NJ")
private let spot = Coordinate(latitude: 40.5187, longitude: -74.4121)
private let start = Date(timeIntervalSince1970: 1_765_000_000)

@Test func aFoundPlaceIsNeverAskedForAgain() throws {
    var book = GeocodeBook()
    #expect(book.lookup(edison, now: start) == .ask)
    book.record(.found(spot), for: edison, at: start)
    #expect(book.lookup(edison, now: start + 400 * 86_400) == .found(spot))
    #expect(book.lookup(GeocodeQuery(address: "edison  nj"), now: start) == .found(spot))
    let reread = try JSONDecoder().decode(GeocodeBook.self, from: JSONEncoder().encode(book))
    #expect(reread.lookup(edison, now: start) == .found(spot))
}

@Test func aPlaceMapKitCantFindIsAskedAgainTheNextDay() {
    var book = GeocodeBook()
    book.record(.notFound, for: edison, at: start)
    #expect(book.lookup(edison, now: start + 3_600) == .notFound)
    #expect(book.lookup(edison, now: start + 86_400) == .ask)
}

@Test func aFailedRequestIsNotRemembered() {
    var book = GeocodeBook()
    book.record(.failed, for: edison, at: start)
    #expect(book.lookup(edison, now: start) == .ask)
}

@Test func aCityWithNoStateIsKeptApartPerDestination() {
    #expect(GeocodeQuery(address: "Kearny", near: "New York, NY").key != GeocodeQuery(address: "Kearny", near: "Saint Charles, IL").key)
    #expect(GeocodeQuery(address: "Kearny").key == "kearny")
}
