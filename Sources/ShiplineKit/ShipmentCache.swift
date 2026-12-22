import Foundation
import ShiplineCore

public struct ShipmentCache: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func onDevice(demo: Bool = false) -> ShipmentCache {
        let directory = AppGroup.containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ShipmentCache(url: directory.appending(path: demo ? "shipments-demo.json" : "shipments.json"))
    }

    public func load() -> LastKnownShipments? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? LastKnownShipments.decode(data)
    }

    public func save(_ known: LastKnownShipments) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try known.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(excluded)
    }
}
