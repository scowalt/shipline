import Foundation

public enum DeliveryListState: Hashable, Sendable {
    case loading
    case unavailable(ShiplineAPIError)
    case known(asOf: Date, failure: ShiplineAPIError?)

    public var asOf: Date? {
        if case .known(let asOf, _) = self { asOf } else { nil }
    }

    public var failure: ShiplineAPIError? {
        switch self {
        case .loading: nil
        case .unavailable(let error): error
        case .known(_, let failure): failure
        }
    }

    public func refreshed(at date: Date) -> DeliveryListState {
        .known(asOf: date, failure: nil)
    }

    public func failed(_ error: ShiplineAPIError) -> DeliveryListState {
        if let asOf { .known(asOf: asOf, failure: error) } else { .unavailable(error) }
    }

    public func notice(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> StaleNotice? {
        guard case .known(let asOf, let failure?) = self else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: asOf), to: calendar.startOfDay(for: now)).day ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let updated = switch days {
        case 0: style.hour().minute()
        case 1..<7: style.weekday(.abbreviated).hour().minute()
        default: style.month(.abbreviated).day()
        }
        return StaleNotice(reason: failure == .offline ? .offline : .refreshFailed, updated: "Updated \(asOf.formatted(updated))")
    }
}

public struct StaleNotice: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case offline
        case refreshFailed

        public var title: String {
            switch self {
            case .offline: "Offline"
            case .refreshFailed: "Can't refresh"
            }
        }
    }

    public var reason: Reason
    public var updated: String

    public init(reason: Reason, updated: String) {
        self.reason = reason
        self.updated = updated
    }
}
