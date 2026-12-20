import ShiplineCore
import SwiftUI

extension DeliveryStatus {
    var tint: Color {
        switch self {
        case .ordered, .awaitingCarrier, .preTransit: .secondary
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
