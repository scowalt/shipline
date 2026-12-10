import Foundation
import Testing

private func appInfoPlist() throws -> [String: Any] {
    let url = Fixtures.directory.deletingLastPathComponent().appending(path: "Support/Shipline-Info.plist")
    return try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
}

@Test func theCommittedInfoPlistCarriesNoAPIToken() throws {
    #expect(try appInfoPlist()["ShiplineAPIToken"] as? String == "")
}

@Test func theInfoPlistSaysWhyTheAppUsesTheCamera() throws {
    #expect((try appInfoPlist()["NSCameraUsageDescription"] as? String)?.isEmpty == false)
}
