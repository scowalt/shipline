import Foundation

public struct DeliveryDay: Codable, Hashable, Sendable {
    public static let shownPackages = 4
    public static let lingerWhenDone: TimeInterval = 30 * 60

    public var packages: [DeliveryLiveState]
    public var out: Int
    public var delivered: Int
    public var more: Int

    public init(packages: [DeliveryLiveState], out: Int, delivered: Int, more: Int) {
        self.packages = packages
        self.out = out
        self.delivered = delivered
        self.more = more
    }

    public init(_ all: [DeliveryLiveState]) {
        self.init(
            packages: Array(all.prefix(Self.shownPackages)),
            out: all.filter(\.phase.isOut).count,
            delivered: all.filter(\.phase.isDelivered).count,
            more: max(all.count - Self.shownPackages, 0)
        )
    }
}

public struct DeliveryLiveState: Codable, Hashable, Identifiable, Sendable {
    public enum Phase: Codable, Hashable, Sendable {
        case out
        case nearby
        case late
        case delivered(at: Int)
        case attempted
        case delayed

        public var isOut: Bool {
            switch self {
            case .out, .nearby, .late: true
            case .delivered, .attempted, .delayed: false
            }
        }

        public var isDelivered: Bool {
            if case .delivered = self { return true }
            return false
        }
    }

    public enum Due: Codable, Hashable, Sendable {
        case window(start: Int, end: Int)
        case by(deadline: Int)
    }

    public var id: String
    public var title: String
    public var carrier: Carrier
    public var phase: Phase
    public var outSince: Int
    public var due: Due?
    public var depot: String?

    public init(id: String, title: String, carrier: Carrier, phase: Phase, outSince: Int, due: Due? = nil, depot: String? = nil) {
        self.id = id
        self.title = title
        self.carrier = carrier
        self.phase = phase
        self.outSince = outSince
        self.due = due
        self.depot = depot
    }
}

extension DeliveryDay {
    public enum Hero: Hashable, Sendable {
        case out(Int)
        case allDelivered
        case stopped
    }

    public enum Tone: Hashable, Sendable {
        case out
        case quiet
        case done
        case problem
    }

    public struct Badge: Hashable, Sendable {
        public var text: String
        public var tone: Tone
    }

    public struct Line: Hashable, Identifiable, Sendable {
        public var id: String
        public var symbol: String
        public var tone: Tone
        public var detail: Badge
        public var title: String
        public var isSettled: Bool
    }

    public var hero: Hero {
        if out > 0 { return .out(out) }
        return packages.allSatisfy(\.phase.isDelivered) && more == 0 ? .allDelivered : .stopped
    }

    public func lines(calendar: Calendar) -> [Line] {
        packages.map { $0.line(calendar: calendar) }
    }

    public func footer(calendar: Calendar) -> String? {
        let stillOut = packages.filter(\.phase.isOut)
        guard let earliest = stillOut.min(by: { $0.outSince < $1.outSince }) else { return nil }
        let since = ClockText.time(earliest.outSince, calendar: calendar)
        if stillOut.count == 1, out == 1, earliest.due == nil {
            return ["On the truck since \(since)", earliest.depot].compactMap(\.self).joined(separator: " · ")
        }
        let carriers = Set(stillOut.map(\.carrier))
        if carriers.count == 1, let carrier = carriers.first {
            return "\(carrier.displayName) · out since \(since)"
        }
        return "Out since \(since)"
    }

    public func compactTrailing(calendar: Calendar) -> Badge? {
        let latestDelivery = packages.filter { $0.deliveredAt != nil }.max { $0.deliveredAt ?? 0 < $1.deliveredAt ?? 0 }
        let shown = packages.first(where: \.phase.isOut) ?? latestDelivery ?? packages.first
        return shown?.detail(calendar: calendar, meridiem: false)
    }

    public var deliveredText: String { "\(delivered) delivered" }

    public var moreText: String? { more > 0 ? "+\(more) more" : nil }

    public func finished(by shipments: [TrackedShipment]) -> DeliveryDay? {
        guard more == 0 else { return nil }
        let byID = Dictionary(shipments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let settled = packages.map { package in
            byID[package.id].flatMap { DeliveryLiveState.Phase(settled: $0.status) }.map { package.settled(as: $0) }
        }
        guard settled.allSatisfy({ $0 != nil }) else { return nil }
        return DeliveryDay(settled.compactMap(\.self))
    }
}

extension DeliveryLiveState {
    func line(calendar: Calendar) -> DeliveryDay.Line {
        let (symbol, tone): (String, DeliveryDay.Tone) = switch phase {
        case .out, .nearby: ("truck.box.fill", .out)
        case .late: ("truck.box.fill", .problem)
        case .delivered: ("checkmark.circle.fill", .done)
        case .attempted: ("door.left.hand.closed", .problem)
        case .delayed: ("exclamationmark.triangle.fill", .problem)
        }
        return DeliveryDay.Line(id: id, symbol: symbol, tone: tone, detail: detail(calendar: calendar, meridiem: true), title: title, isSettled: phase.isDelivered)
    }

    public func detail(calendar: Calendar, meridiem: Bool) -> DeliveryDay.Badge {
        switch phase {
        case .nearby: DeliveryDay.Badge(text: "Nearby", tone: .out)
        case .delivered(let at): DeliveryDay.Badge(text: ClockText.time(at, calendar: calendar, meridiem: meridiem), tone: .done)
        case .attempted: DeliveryDay.Badge(text: "Retry", tone: .problem)
        case .delayed: DeliveryDay.Badge(text: "Delayed", tone: .problem)
        case .late:
            if meridiem, let due = dueText(calendar: calendar, meridiem: meridiem) {
                DeliveryDay.Badge(text: "late, was \(due)", tone: .problem)
            } else {
                DeliveryDay.Badge(text: "late", tone: .problem)
            }
        case .out:
            if let due = dueText(calendar: calendar, meridiem: meridiem) {
                DeliveryDay.Badge(text: due, tone: .out)
            } else {
                DeliveryDay.Badge(text: carrier.displayName, tone: .quiet)
            }
        }
    }

    private func dueText(calendar: Calendar, meridiem: Bool) -> String? {
        switch due {
        case .window(let start, let end): ClockText.window(start, end, calendar: calendar, meridiem: meridiem)
        case .by(let deadline): "by \(ClockText.time(deadline, calendar: calendar, meridiem: meridiem))"
        case nil: nil
        }
    }

    var deliveredAt: Int? {
        if case .delivered(let at) = phase { return at }
        return nil
    }

    func settled(as phase: Phase) -> DeliveryLiveState {
        var settled = self
        settled.phase = phase
        return settled
    }
}

extension DeliveryLiveState.Phase {
    init?(settled status: DeliveryStatus) {
        switch status {
        case .delivered(let at), .readyForPickup(let at): self = .delivered(at: Int(at.timeIntervalSince1970.rounded()))
        case .attemptFailed: self = .attempted
        case .exception, .returnedToSender: self = .delayed
        case .ordered, .awaitingCarrier, .preTransit, .inTransit, .outForDelivery: return nil
        }
    }
}

enum ClockText {
    static func time(_ seconds: Int, calendar: Calendar, meridiem: Bool = true) -> String {
        let clock = Clock(seconds, calendar: calendar)
        return meridiem ? "\(clock.digits) \(clock.meridiem)" : clock.digits
    }

    static func window(_ start: Int, _ end: Int, calendar: Calendar, meridiem: Bool) -> String {
        let first = Clock(start, calendar: calendar)
        let last = Clock(end, calendar: calendar)
        guard meridiem else { return "\(first.digits)–\(last.digits)" }
        let opening = first.meridiem == last.meridiem ? first.digits : "\(first.digits) \(first.meridiem)"
        return "\(opening)–\(last.digits) \(last.meridiem)"
    }

    private struct Clock {
        var digits: String
        var meridiem: String

        init(_ seconds: Int, calendar: Calendar) {
            let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(seconds)))
            let hour = parts.hour ?? 0
            let minute = parts.minute ?? 0
            let twelve = hour % 12 == 0 ? 12 : hour % 12
            digits = minute == 0 ? "\(twelve)" : String(format: "%d:%02d", twelve, minute)
            meridiem = hour < 12 ? "AM" : "PM"
        }
    }
}
