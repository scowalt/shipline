import Foundation
import ShiplineCore

public struct PlaceStore: Sendable {
    private let url: URL

    public init(url: URL? = nil) {
        let directory = AppGroup.containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.url = url ?? directory.appending(path: "places.json")
    }

    public func load() -> [Place] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: data)) ?? []
    }

    public func save(_ places: [Place]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(places).write(to: url, options: [.atomic, .completeFileProtection])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(excluded)
    }
}
