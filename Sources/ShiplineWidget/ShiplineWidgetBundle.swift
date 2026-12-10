import SwiftUI
import WidgetKit

@main
struct ShiplineWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextDeliveryWidget()
        DeliveryLiveActivity()
    }
}
