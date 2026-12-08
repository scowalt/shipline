import Foundation

public enum DeliveryStatus: Codable, Hashable, Sendable {
    case awaitingCarrier
    case preTransit
    case inTransit
    case outForDelivery
    case readyForPickup(at: Date)
    case delivered(at: Date)
    case attemptFailed(reason: String)
    case exception(reason: String)
    case returnedToSender

    public var isTerminal: Bool {
        switch self {
        case .delivered, .returnedToSender: true
        default: false
        }
    }
}

public struct PickupInfo: Codable, Hashable, Sendable {
    public var room: String
    public var location: String?
    public var pin: String?
    public var readyAt: Date

    public init(room: String, location: String? = nil, pin: String? = nil, readyAt: Date) {
        self.room = room
        self.location = location
        self.pin = pin
        self.readyAt = readyAt
    }

    public var qrPayload: String? {
        pin.map { "PIN::\($0)" }
    }

    public var summary: String {
        if let location, !location.isEmpty {
            return "\(room) · \(location)"
        }
        return room
    }
}

public struct TrackingEvent: Codable, Hashable, Sendable {
    public var occurredAt: Date
    public var status: DeliveryStatus
    public var summary: String
    public var location: String?

    public init(occurredAt: Date, status: DeliveryStatus, summary: String, location: String? = nil) {
        self.occurredAt = occurredAt
        self.status = status
        self.summary = summary
        self.location = location
    }
}

public enum DeliveryEstimate: Codable, Hashable, Sendable {
    case day(Date)
    case window(DateInterval)

    public var day: Date {
        switch self {
        case .day(let date): date
        case .window(let interval): interval.start
        }
    }
}

public struct Shipment: Codable, Hashable, Identifiable, Sendable {
    public var id: TrackingNumber { trackingNumber }
    public var trackingNumber: TrackingNumber
    public var carrier: Carrier
    public var label: String?
    public var estimate: DeliveryEstimate?
    public var events: [TrackingEvent]

    public init(trackingNumber: TrackingNumber, carrier: Carrier, label: String? = nil, estimate: DeliveryEstimate? = nil, events: [TrackingEvent] = []) {
        self.trackingNumber = trackingNumber
        self.carrier = carrier
        self.label = label
        self.estimate = estimate
        self.events = events
    }

    public var timeline: [TrackingEvent] { events.sorted { $0.occurredAt > $1.occurredAt } }

    public var status: DeliveryStatus { timeline.first?.status ?? .awaitingCarrier }
}
