import Foundation
import ShiplineCore

public struct SnapshotStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var shared: SnapshotStore? {
        AppGroup.containerURL.map { SnapshotStore(directory: $0.appending(path: "Snapshots", directoryHint: .isDirectory)) }
    }

    public func latest() -> DeliverySnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? DeliverySnapshot.decode(data)
    }

    public func save(_ snapshot: DeliverySnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try snapshot.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private var url: URL { directory.appending(path: "snapshot-app.json") }
}
