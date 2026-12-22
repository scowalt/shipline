import Foundation

enum WireStatus: String {
    case ordered = "Ordered"
    case preTransit = "PreTransit"
    case inTransit = "InTransit"
    case outForDelivery = "OutForDelivery"
    case readyForPickup = "ReadyForPickup"
    case delivered = "Delivered"
    case attemptFailed = "AttemptFailed"
    case exception = "Exception"
    case returnedToSender = "ReturnedToSender"

    init?(_ status: DeliveryStatus) {
        switch status {
        case .ordered: self = .ordered
        case .awaitingCarrier: return nil
        case .preTransit: self = .preTransit
        case .inTransit: self = .inTransit
        case .outForDelivery: self = .outForDelivery
        case .readyForPickup: self = .readyForPickup
        case .delivered: self = .delivered
        case .attemptFailed: self = .attemptFailed
        case .exception: self = .exception
        case .returnedToSender: self = .returnedToSender
        }
    }

    func status(at date: Date, summary: String) -> DeliveryStatus {
        switch self {
        case .ordered: .ordered
        case .preTransit: .preTransit
        case .inTransit: .inTransit
        case .outForDelivery: .outForDelivery
        case .readyForPickup: .readyForPickup(at: date)
        case .delivered: .delivered(at: date)
        case .attemptFailed: .attemptFailed(reason: summary)
        case .exception: .exception(reason: summary)
        case .returnedToSender: .returnedToSender
        }
    }
}

struct WireEventBody: Encodable {
    var occurred_at: String
    var status: String
    var summary: String
    var location: String?

    init?(_ event: TrackingEvent, occurredAt: String) {
        guard let status = WireStatus(event.status) else { return nil }
        occurred_at = occurredAt
        self.status = status.rawValue
        summary = event.summary
        location = event.location
    }
}
