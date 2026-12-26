import Foundation
import ShiplineCore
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

@Test func theInfoPlistPermitsTheBackgroundRefresh() throws {
    let plist = try appInfoPlist()
    #expect(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [AppIdentity.refreshTaskID])
    let modes = try #require(plist["UIBackgroundModes"] as? [String])
    #expect(Set(modes).isSuperset(of: ["fetch", "remote-notification"]))
}
