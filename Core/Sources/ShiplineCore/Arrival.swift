import Foundation

public enum Arrival: Hashable, Sendable {
    case readyForPickup
    case delivered
    case inDays(Int)
    case overdue
    case unknown

    public init(status: DeliveryStatus, expected: Date?, now: Date, calendar: Calendar) {
        switch status {
        case .readyForPickup:
            self = .readyForPickup
            return
        case .delivered:
            self = .delivered
            return
        case .outForDelivery:
            self = .inDays(0)
            return
        default:
            break
        }
        guard let expected, !status.isTerminal else {
            self = .unknown
            return
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expected)).day ?? 0
        self = days < 0 ? .overdue : .inDays(days)
    }
}

extension TrackedShipment {
    public func arrival(now: Date = .now, calendar: Calendar = .current) -> Arrival {
        Arrival(status: status, expected: shipment.expectedDelivery, now: now, calendar: calendar)
    }
}
