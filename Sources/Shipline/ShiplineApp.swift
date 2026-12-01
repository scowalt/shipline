import SwiftUI

@main
struct ShiplineApp: App {
    @State private var store = ShipmentStore()

    var body: some Scene {
        WindowGroup {
            DeliveryListView(store: store)
        }
    }
}
