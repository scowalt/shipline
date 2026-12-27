import Foundation
import ShiplineCore

public struct ShipmentCache: Sendable {
    private let url: URL
    private let errors: NativeErrors?

    public init(url: URL) {
        self.init(url: url, errors: nil)
    }

    init(url: URL, errors: NativeErrors?) {
        self.url = url
        self.errors = errors
    }

    public static func onDevice(demo: Bool = false) -> ShipmentCache {
        ShipmentCache(url: directory.appending(path: demo ? "shipments-demo.json" : "shipments.json"), errors: demo ? nil : .shared)
    }

    private static var directory: URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        return applicationSupport
        #else
        return AppGroup.containerURL ?? applicationSupport
        #endif
    }

    public func load() -> LastKnownShipments? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileReadNoPermission {
            return nil
        } catch {
            errors?.report(.cacheRead)
            return nil
        }
        do {
            return try LastKnownShipments.decode(data) { errors?.report(.cacheDecode) }
        } catch {
            errors?.report(.cacheDecode)
            return nil
        }
    }

    public func save(_ known: LastKnownShipments) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try known.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var target = url
            try target.setResourceValues(excluded)
        } catch {
            if (error as? CocoaError)?.code != .fileWriteNoPermission { errors?.report(.cacheWrite) }
            throw error
        }
    }
}
