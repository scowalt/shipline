import SwiftUI

@main
struct ShiplineMacApp: App {
    static let mainWindow = "deliveries"

    @NSApplicationDelegateAdaptor private var delegate: ShiplineMacAppDelegate

    private var store: ShipmentStore { delegate.store }

    var body: some Scene {
        Window("Shipline", id: Self.mainWindow) {
            DeliveryListView(store: store)
                .frame(minWidth: 420, minHeight: 520)
        }
        .defaultSize(width: 480, height: 680)

        MenuBarExtra {
            MenuBarDeliveries(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
