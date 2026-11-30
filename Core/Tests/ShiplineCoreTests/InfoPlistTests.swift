import Foundation
import Testing

@Test func theCommittedInfoPlistCarriesNoAPIToken() throws {
    let url = Fixtures.directory.deletingLastPathComponent().appending(path: "Support/Shipline-Info.plist")
    let plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
    #expect(plist["ShiplineAPIToken"] as? String == "")
}
