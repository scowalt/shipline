import Foundation
import MapKit
import ShiplineCore

public actor GeocodeCache {
    public typealias Resolver = @Sendable (String, Coordinate?) async -> GeocodeAnswer

    private var book: GeocodeBook
    private let url: URL?
    private let resolve: Resolver
    private var queue: Task<Void, Never>?
    private var running: [String: Task<GeocodeAnswer, Never>] = [:]

    public init(url: URL?, resolve: @escaping Resolver) {
        self.url = url
        self.resolve = resolve
        book = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(GeocodeBook.self, from: $0) } ?? GeocodeBook()
    }

    public static func onDevice() -> GeocodeCache {
        let directory = AppGroup.containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return GeocodeCache(url: directory.appending(path: "geocode-cache.json"), resolve: mapKit)
    }

    public static func fixed(_ coordinates: [String: Coordinate]) -> GeocodeCache {
        GeocodeCache(url: nil) { address, _ in coordinates[address].map(GeocodeAnswer.found) ?? .notFound }
    }

    public func coordinate(for query: GeocodeQuery) async -> Coordinate? {
        switch book.lookup(query, now: .now) {
        case .found(let coordinate): return coordinate
        case .notFound: return nil
        case .ask: break
        }
        let center: Coordinate? = if let near = query.near { await coordinate(for: GeocodeQuery(address: near)) } else { nil }
        if let task = running[query.key] {
            return Self.coordinate(await task.value)
        }
        let previous = queue
        let task = Task { [resolve] in
            await previous?.value
            return await resolve(query.address, center)
        }
        running[query.key] = task
        queue = Task { _ = await task.value }
        let answer = await task.value
        running[query.key] = nil
        book.record(answer, for: query, at: .now)
        save()
        return Self.coordinate(answer)
    }

    private static func coordinate(_ answer: GeocodeAnswer) -> Coordinate? {
        if case .found(let coordinate) = answer { return coordinate }
        return nil
    }

    private func save() {
        guard let url, let data = try? JSONEncoder().encode(book) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(excluded)
    }

    @MainActor
    private static func mapKit(_ address: String, near center: Coordinate?) async -> GeocodeAnswer {
        guard let request = MKGeocodingRequest(addressString: address) else { return .notFound }
        if let center {
            request.region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                latitudinalMeters: 250_000,
                longitudinalMeters: 250_000
            )
        }
        do {
            guard let location = try await request.mapItems.first?.location else { return .notFound }
            return .found(Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
        } catch let error as MKError where error.code == .placemarkNotFound {
            return .notFound
        } catch {
            return .failed
        }
    }
}
