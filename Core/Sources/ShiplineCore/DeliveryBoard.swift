import Foundation

public struct DeliveryBoard: Hashable, Sendable {
    public struct Entry<Note: Hashable & Sendable>: Hashable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var carrier: Carrier?
        public var merchant: String?
        public var note: Note

        public var sourceDisplayName: String { carrier?.displayName ?? merchant ?? "" }
    }

    public enum TodayNote: Hashable, Sendable {
        case window(String)
        case onTheWay
        case retry
        case delayed
    }

    public enum LaterNote: Hashable, Sendable {
        case day(String)
        case late
        case noDate
    }

    public var today: [Entry<TodayNote>] = []
    public var pickup: [Entry<PickupInfo?>] = []
    public var later: [Entry<LaterNote>] = []

    public init(_ snapshot: DeliverySnapshot, now: Date, calendar: Calendar = .current) {
        for delivery in snapshot.deliveries {
            if delivery.status == .ordered {
                switch delivery.arrival(now: now, calendar: calendar) {
                case .inDays:
                    later.append(Entry(delivery, note: .day(Self.dayText(delivery.estimate?.day ?? now, now: now, calendar: calendar))))
                case .overdue:
                    later.append(Entry(delivery, note: .late))
                case .readyForPickup, .unknown, .delivered:
                    later.append(Entry(delivery, note: .noDate))
                }
                continue
            }
            switch delivery.arrival(now: now, calendar: calendar) {
            case .readyForPickup:
                pickup.append(Entry(delivery, note: delivery.pickup))
            case .inDays(0):
                today.append(Entry(delivery, note: TodayNote(delivery, now: now, calendar: calendar)))
            case .inDays:
                later.append(Entry(delivery, note: .day(Self.dayText(delivery.estimate?.day ?? now, now: now, calendar: calendar))))
            case .overdue:
                later.append(Entry(delivery, note: .late))
            case .unknown, .delivered:
                later.append(Entry(delivery, note: .noDate))
            }
        }
    }

    public var isEmpty: Bool { today.isEmpty && pickup.isEmpty && later.isEmpty }

    public var inlineText: String {
        let urgent = [(today.count, "today"), (pickup.count, "pickup")].filter { $0.0 > 0 }
        if !urgent.isEmpty {
            return urgent.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        }
        guard let next = later.first else { return "Nothing on the way" }
        if later.count == 1 {
            return "\(next.title) · \(next.note.text)"
        }
        guard case .day(let day) = next.note else { return "\(later.count) later" }
        return "\(later.count) later · next \(day)"
    }

    private static func dayText(_ day: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
        return days < 7 ? day.formatted(style.weekday(.abbreviated)) : day.formatted(style.month(.abbreviated).day())
    }
}

extension DeliveryBoard.Entry {
    init(_ delivery: UpcomingDelivery, note: Note) {
        self.init(id: delivery.id, title: delivery.title, carrier: delivery.carrier, merchant: delivery.merchant, note: note)
    }
}

extension DeliveryBoard.TodayNote {
    init(_ delivery: UpcomingDelivery, now: Date, calendar: Calendar) {
        switch delivery.status {
        case .attemptFailed:
            self = .retry
        case .exception:
            self = .delayed
        default:
            if case .window(let interval) = delivery.estimate, interval.end > now, let text = delivery.estimate?.windowText(calendar: calendar) {
                self = .window(text)
            } else {
                self = .onTheWay
            }
        }
    }

    public var shortText: String? {
        switch self {
        case .window(let text): text
        case .onTheWay: nil
        case .retry: "Retry"
        case .delayed: "Delayed"
        }
    }
}

extension DeliveryBoard.LaterNote {
    public var text: String {
        switch self {
        case .day(let day): day
        case .late: "late"
        case .noDate: "no date"
        }
    }
}
