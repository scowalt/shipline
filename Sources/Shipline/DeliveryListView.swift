import ShiplineCore
import SwiftUI

struct DeliveryListView: View {
    @State private var store = ShipmentStore()
    @State private var adding = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Deliveries")
                .navigationDestination(for: TrackedShipment.self) { ShipmentDetailView(shipment: $0) }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink { AmazonView() } label: { Label("Amazon", systemImage: "gearshape") }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add", systemImage: "plus") { adding = true }
                    }
                }
                .refreshable {
                    await store.refresh()
                    await syncAmazon { await AmazonSyncer.shared.syncIfEnabled() }
                }
                .task {
                    await store.refresh()
                    await syncAmazon { await AmazonSyncer.shared.syncIfDue() }
                }
                .sheet(isPresented: $adding) { AddShipmentView(store: store) }
        }
    }

    private func syncAmazon(_ sync: () async -> Void) async {
        let before = AmazonSyncer.shared.lastSynced
        await sync()
        if AmazonSyncer.shared.lastSynced != before { await store.refresh() }
    }

    @ViewBuilder private var content: some View {
        switch store.load {
        case .loading where store.shipments.isEmpty:
            ProgressView()
        case .failed(let error) where store.shipments.isEmpty:
            ContentUnavailableView {
                Label("Can't Load Deliveries", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error.message)
            } actions: {
                Button("Try Again") { Task { await store.refresh() } }
            }
        default:
            if store.shipments.isEmpty {
                ContentUnavailableView {
                    Label("No Deliveries", systemImage: "shippingbox")
                } description: {
                    Text(store.unreadable > 0 ? ShipmentsResponse.unreadableNotice(store.unreadable) : "Add a tracking number to follow a package.")
                } actions: {
                    Button("Add Delivery") { adding = true }
                }
            } else {
                List {
                    Section {
                        ForEach(store.shipments) { shipment in
                            NavigationLink(value: shipment) { ShipmentRow(shipment: shipment) }
                        }
                    } footer: {
                        if store.unreadable > 0 {
                            Text(ShipmentsResponse.unreadableNotice(store.unreadable))
                        }
                    }
                }
            }
        }
    }
}

struct ShipmentRow: View {
    let shipment: TrackedShipment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(shipment.title).font(.headline).lineLimit(1)
                Spacer()
                Text(shipment.carrier.displayName).font(.caption).foregroundStyle(.secondary)
            }
            StatusBadge(status: shipment.status)
            if let event = shipment.latestEvent {
                Text([event.summary, event.location].compactMap(\.self).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(event.occurredAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}
