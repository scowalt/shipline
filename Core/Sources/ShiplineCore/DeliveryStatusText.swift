extension DeliveryStatus {
    public var title: String {
        switch self {
        case .ordered: "Not yet shipped"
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

    public var symbol: String {
        switch self {
        case .ordered: "bag"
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
}
