import SwiftUI

@main
struct ShiplineMacApp: App {
    @NSApplicationDelegateAdaptor private var snapshot: SnapshotDelegate
    @State private var store = ShipmentStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarDeliveries(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
