import SwiftUI

struct DeliveryListView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("No Deliveries", systemImage: "shippingbox")
                .navigationTitle("Deliveries")
        }
    }
}
