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
        Arrival(status: status, expected: shipment.estimate?.day, now: now, calendar: calendar)
    }
}

extension DeliveryEstimate {
    public func windowText(calendar: Calendar) -> String? {
        guard case .window(let interval) = self else { return nil }
        let start = ClockTime(interval.start, calendar: calendar)
        let end = ClockTime(interval.end, calendar: calendar)
        let first = start.meridiem == end.meridiem ? start.digits : "\(start.digits) \(start.meridiem)"
        return "\(first)–\(end.digits) \(end.meridiem)"
    }
}

private struct ClockTime {
    var digits: String
    var meridiem: String

    init(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let twelve = hour % 12 == 0 ? 12 : hour % 12
        digits = minute == 0 ? "\(twelve)" : String(format: "%d:%02d", twelve, minute)
        meridiem = hour < 12 ? "AM" : "PM"
    }
}

extension TrackedShipment {
    public var upcomingEstimate: DeliveryEstimate? {
        switch status {
        case .ordered, .awaitingCarrier, .preTransit, .inTransit, .outForDelivery: shipment.estimate
        default: nil
        }
    }

    public func deliveryWindow(now: Date = .now, calendar: Calendar = .current) -> String? {
        guard case .window(let interval) = upcomingEstimate, interval.end > now else { return nil }
        return upcomingEstimate?.windowText(calendar: calendar)
    }
}
