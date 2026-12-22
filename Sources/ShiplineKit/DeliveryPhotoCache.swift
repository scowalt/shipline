import Foundation
import ShiplineCore

public struct DeliveryPhotoCache: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func onDevice() -> DeliveryPhotoCache {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return DeliveryPhotoCache(directory: caches.appending(path: "DeliveryPhotos", directoryHint: .isDirectory))
    }

    public func photo(for shipmentID: String) -> DeliveryPhoto? {
        (try? Data(contentsOf: url(for: shipmentID))).flatMap(DeliveryPhoto.init)
    }

    public func save(_ photo: DeliveryPhoto, for shipmentID: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try photo.data.write(to: url(for: shipmentID), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func url(for shipmentID: String) -> URL {
        directory.appending(component: shipmentID)
    }
}
