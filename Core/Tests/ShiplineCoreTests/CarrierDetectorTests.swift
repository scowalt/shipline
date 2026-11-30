import ShiplineCore
import Testing

struct DetectionCase: Decodable, CustomTestStringConvertible {
    var number: String
    var carriers: [Carrier]
    var testDescription: String { number }

    static func all() throws -> [DetectionCase] {
        try Fixtures.decode([DetectionCase].self, "carrier-detection.json")
    }
}

@Test(arguments: try DetectionCase.all())
func detectsTheCarrierFromTheFixture(_ testCase: DetectionCase) throws {
    let number = try #require(TrackingNumber(testCase.number))
    #expect(CarrierDetector.candidates(for: number) == testCase.carriers)
}

@Test func detectReturnsNilWhenNoCarrierMatches() throws {
    #expect(CarrierDetector.detect(try #require(TrackingNumber("NOTANUMBER"))) == nil)
}

@Test func trackingNumbersRejectTooShortInput() {
    #expect(TrackingNumber("1Z 9") == nil)
}
