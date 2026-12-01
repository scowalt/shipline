import ShiplineCore
import SwiftUI

extension DeliveryStatus {
    var title: String {
        switch self {
        case .awaitingCarrier: "Waiting on carrier"
        case .preTransit: "Label created"
        case .inTransit: "In transit"
        case .outForDelivery: "Out for delivery"
        case .readyForPickup: "Ready for pickup"
        case .delivered: "Delivered"
        case .attemptFailed: "Delivery attempted"
        case .exception: "Exception"
        case .returnedToSender: "Returned to sender"
        }
    }

    var symbol: String {
        switch self {
        case .awaitingCarrier: "clock"
        case .preTransit: "tag"
        case .inTransit: "shippingbox"
        case .outForDelivery: "truck.box"
        case .readyForPickup: "shippingbox.fill"
        case .delivered: "checkmark.circle.fill"
        case .attemptFailed: "door.left.hand.closed"
        case .exception: "exclamationmark.triangle.fill"
        case .returnedToSender: "arrow.uturn.backward.circle"
        }
    }

    var tint: Color {
        switch self {
        case .awaitingCarrier, .preTransit: .secondary
        case .inTransit: .blue
        case .outForDelivery: .orange
        case .readyForPickup: .teal
        case .delivered: .green
        case .attemptFailed, .exception, .returnedToSender: .red
        }
    }
}

struct StatusBadge: View {
    let status: DeliveryStatus

    var body: some View {
        Label(status.title, systemImage: status.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(status.tint)
    }
}
