import Foundation

public struct RefreshPolicy: Hashable, Sendable {
    public static let foreground = RefreshPolicy(maxAge: 60)

    public let maxAge: TimeInterval

    public init(maxAge: TimeInterval) {
        self.maxAge = maxAge
    }

    public func isStale(lastRefreshed: Date?, now: Date = .now) -> Bool {
        guard let lastRefreshed else { return true }
        let elapsed = now.timeIntervalSince(lastRefreshed)
        return elapsed < 0 || elapsed >= maxAge
    }
}
