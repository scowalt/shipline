import Foundation

public enum GeocodeAnswer: Hashable, Sendable {
    case found(Coordinate)
    case notFound
    case failed
}

public enum GeocodeLookup: Hashable, Sendable {
    case found(Coordinate)
    case notFound
    case ask
}

public struct GeocodeBook: Codable, Hashable, Sendable {
    public enum Entry: Codable, Hashable, Sendable {
        case found(Coordinate)
        case notFound(at: Date)
    }

    public static let retryNotFoundAfter: TimeInterval = 86_400

    public var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    public func lookup(_ query: GeocodeQuery, now: Date) -> GeocodeLookup {
        switch entries[query.key] {
        case .found(let coordinate): .found(coordinate)
        case .notFound(let at) where now.timeIntervalSince(at) < Self.retryNotFoundAfter: .notFound
        case .notFound, nil: .ask
        }
    }

    public mutating func record(_ answer: GeocodeAnswer, for query: GeocodeQuery, at now: Date) {
        switch answer {
        case .found(let coordinate): entries[query.key] = .found(coordinate)
        case .notFound: entries[query.key] = .notFound(at: now)
        case .failed: break
        }
    }
}
