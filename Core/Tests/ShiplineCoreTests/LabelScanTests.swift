import Foundation
import ShiplineCore
import Testing

struct LabelCase: Decodable, CustomTestStringConvertible {
    enum Format: String, Decodable {
        case unconfirmed
    }

    var label: String
    var payloads: [String]
    var number: String?
    var carrier: Carrier?
    var format: Format?
    var testDescription: String { label }

    static func all() throws -> [LabelCase] {
        try Fixtures.decode([LabelCase].self, "label-barcodes.json")
    }
}

@Test(arguments: try LabelCase.all())
func readsTheTrackingNumberFromTheBarcodesOnALabel(_ testCase: LabelCase) throws {
    let number = LabelScan.best(testCase.payloads)
    #expect(number?.value == testCase.number)
    #expect(number.flatMap(CarrierDetector.detect) == testCase.carrier)
}

@Test func onTracAndLaserShipBarcodesAreTheOnlyFormatsNoRealLabelHasConfirmed() throws {
    let unconfirmed = try LabelCase.all().filter { $0.format == .unconfirmed }.compactMap(\.carrier)
    #expect(Set(unconfirmed) == [.ontrac, .lasership])
}

@Test func aPayloadWithNoKnownCarrierIsNotATrackingNumber() {
    #expect(LabelScan.trackingNumber(fromPayload: "42010001") == nil)
    #expect(LabelScan.trackingNumber(fromPayload: "hello world") == nil)
}

@Test func aPastedNumberIsCleanedTheSameWayAsAScannedOne() {
    #expect(LabelScan.trackingNumber(fromPayload: "4201 0001 9261 2900 0000 0000 0123 45")?.value == "9261290000000000012345")
}

struct ScanOutcomeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var shipments: [TrackedShipment] { SampleShipments.all(now: now) }

    func shipment(_ number: String) throws -> TrackedShipment {
        try #require(shipments.first { $0.trackingNumber?.value == number })
    }

    func classify(_ payload: String) throws -> ScanOutcome {
        ScanOutcome.classify(try #require(LabelScan.trackingNumber(fromPayload: payload)), among: shipments)
    }

    @Test func anActiveBoxScannedFromItsFedExBarcodeIsAlreadyTracked() throws {
        #expect(try classify("9622000000012345678010000000000001") == .tracked(try shipment("000000000001")))
    }

    @Test func aBoxOnTheDoneListIsAlreadyTracked() throws {
        let done = try shipment("1Z0000000000000003")
        #expect(done.isArchived)
        #expect(ScanOutcome.classify(try #require(done.trackingNumber), among: shipments) == .tracked(done))
    }

    @Test func anAmazonNumberShiplineDoesNotHaveYetWaitsForAmazonSync() throws {
        let number = try #require(TrackingNumber("TBA123456789012"))
        #expect(try classify("TBA123456789012") == .amazonNotSynced(number))
    }

    @Test func aDHLNumberCannotBeTracked() throws {
        let number = try #require(TrackingNumber("9876543213"))
        #expect(try classify("9876543213") == .unsupported(number, .dhl))
        #expect(try !classify("9876543213").canAdd)
    }

    @Test func aNewUPSNumberCanBeAdded() throws {
        let number = try #require(TrackingNumber("1Z4E8V310391234560"))
        #expect(try classify("1Z4E8V310391234560") == .new(number, .ups))
        #expect(try classify("1Z4E8V310391234560").canAdd)
    }

    @Test func aNumberWithNoKnownCarrierCanStillBeAddedWithAChosenCarrier() throws {
        let number = try #require(TrackingNumber("NOTANUMBER"))
        #expect(ScanOutcome.classify(number, among: shipments) == .new(number, nil))
    }
}
