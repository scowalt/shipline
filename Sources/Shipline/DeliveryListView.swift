import ShiplineCore
import ShiplineKit
import SwiftUI

struct DeliveryListView: View {
    let store: ShipmentStore
    @State private var adding = false
    @State private var places = PlacesModel.shared
    @State private var query = ""
    @State private var path = NavigationPath()
    @State private var openedDemoShipment = false

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Deliveries")
                .searchable(text: $query, prompt: "Items, tracking or order numbers")
                .navigationDestination(for: TrackedShipment.self) { ShipmentDetailView(store: store, shipmentID: $0.id) }
                .toolbar {
                    ToolbarItem(placement: .leadingBar) {
                        NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add", systemImage: "plus") { adding = true }
                    }
                }
                .refreshable {
                    await places.sync()
                    await store.refresh()
                    await syncAmazon { await AmazonSyncer.shared.syncIfEnabled() }
                }
                .task { await refreshWhenStale() }
                .onAppBecomeActive { Task { await refreshWhenStale() } }
                .sheet(isPresented: $adding) { AddShipmentView(store: store) }
                .onChange(of: store.shipments) { openDemoShipment() }
        }
    }

    private func openDemoShipment() {
        guard !openedDemoShipment, let id = DemoShipmentSource.openedShipmentID, let shipment = store.shipments.first(where: { $0.id == id }) else { return }
        openedDemoShipment = true
        path.append(shipment)
    }

    private func refreshWhenStale() async {
        guard store.isStale else { return }
        await places.sync()
        await store.refreshIfStale()
        await syncAmazon { await AmazonSyncer.shared.syncIfDue() }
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
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else if store.active.isEmpty {
                ContentUnavailableView {
                    Label("No Deliveries", systemImage: "shippingbox")
                } description: {
                    Text(store.unreadable > 0 ? ShipmentsResponse.unreadableNotice(store.unreadable) : "Add a tracking number to follow a package.")
                } actions: {
                    Button("Add Delivery") { adding = true }
                    if !store.archived.isEmpty { doneLink }
                }
            } else {
                let sections = DeliveryGroups.sections(store.active, places: places.places)
                let mapCard = DeliveryMapCard(shipments: store.active, places: places.places)
                List {
                    if mapCard.isWorthShowing {
                        Section { mapCard.listRowInsets(EdgeInsets()) }
                    }
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.shipments) { shipment in
                                NavigationLink(value: shipment) { ShipmentRow(shipment: shipment) }
                                    .swipeActions { ArchiveButton(store: store, shipment: shipment) }
                            }
                        } header: {
                            Label(section.title, systemImage: section.kind.symbol)
                        } footer: {
                            if section.id == sections.last?.id, store.unreadable > 0 {
                                Text(ShipmentsResponse.unreadableNotice(store.unreadable))
                            }
                        }
                    }
                    if !store.archived.isEmpty {
                        Section { doneLink }
                    }
                }
            }
        }
    }

    private var searchResults: some View {
        let matches = store.shipments.filter { $0.matches(search: query) }
        return List {
            ForEach(matches) { shipment in
                NavigationLink(value: shipment) { ShipmentRow(shipment: shipment) }
                    .swipeActions { ArchiveButton(store: store, shipment: shipment) }
            }
        }
        .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private var doneLink: some View {
        NavigationLink {
            DoneListView(store: store)
        } label: {
            LabeledContent {
                Text(store.archived.count, format: .number)
            } label: {
                Label("Done", systemImage: "checkmark.circle")
            }
        }
    }
}

struct DoneListView: View {
    let store: ShipmentStore

    var body: some View {
        List {
            ForEach(store.archived) { shipment in
                NavigationLink(value: shipment) { ShipmentRow(shipment: shipment) }
                    .swipeActions { ArchiveButton(store: store, shipment: shipment) }
            }
        }
        .overlay {
            if store.archived.isEmpty {
                ContentUnavailableView("Nothing Done", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("Done")
    }
}

struct ArchiveButton: View {
    let store: ShipmentStore
    let shipment: TrackedShipment

    var body: some View {
        Button {
            Task { try? await store.setArchived(!shipment.isArchived, for: shipment.id) }
        } label: {
            if shipment.isArchived {
                Label("Restore", systemImage: "arrow.uturn.backward")
            } else {
                Label("Done", systemImage: "checkmark")
            }
        }
        .tint(shipment.isArchived ? .blue : .green)
    }
}

struct ShipmentRow: View {
    let shipment: TrackedShipment

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ArrivalBadge(arrival: shipment.arrival(), status: shipment.status)
            details
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(shipment.title).font(.headline).lineLimit(1)
                Spacer()
                Text(shipment.carrier.displayName).font(.caption).foregroundStyle(.secondary)
            }
            if let window = shipment.deliveryWindow() {
                Text(window)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(shipment.status.tint)
                    .accessibilityLabel("Arrives \(window)")
            }
            if let pickup = shipment.pickup {
                Text(pickup.summary)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.teal)
                    .lineLimit(1)
                Text(pickup.readyAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if let event = shipment.latestEvent {
                Text([event.summary, event.location].compactMap(\.self).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(event.occurredAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if shipment.status != .awaitingCarrier {
                Text(shipment.status.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ArrivalBadge: View {
    let arrival: Arrival
    let status: DeliveryStatus

    private var tint: Color { status.tint }

    var body: some View {
        VStack(spacing: 0) {
            switch arrival {
            case .inDays(0):
                Image(systemName: "truck.box.fill").font(.title2)
                Text("today").font(.caption2.weight(.semibold))
            case .inDays(let days):
                Text(days, format: .number).font(.system(.title, design: .rounded, weight: .bold))
                Text(days == 1 ? "day" : "days").font(.caption2.weight(.semibold))
            case .readyForPickup:
                Image(systemName: "shippingbox.fill").font(.title2)
                Text("pickup").font(.caption2.weight(.semibold))
            case .delivered:
                Image(systemName: "checkmark").font(.title2.weight(.bold))
            case .overdue:
                Image(systemName: "exclamationmark").font(.title2.weight(.bold))
                Text("late").font(.caption2.weight(.semibold))
            case .unknown where status == .awaitingCarrier:
                Text("waiting on carrier")
                    .font(.system(size: 10, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 3)
            case .unknown:
                Image(systemName: status.symbol).font(.title2)
            }
        }
        .foregroundStyle(tint)
        .frame(width: 52, height: 52)
        .background(tint.opacity(0.14), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch arrival {
        case .inDays(0): "Arrives today"
        case .inDays(1): "Arrives in 1 day"
        case .inDays(let days): "Arrives in \(days) days"
        case .readyForPickup: "Ready for pickup"
        case .delivered: "Delivered"
        case .overdue: "Past its estimated delivery"
        case .unknown: "\(status.title), no delivery estimate"
        }
    }
}

extension DeliverySection.Kind {
    var symbol: String {
        switch self {
        case .place: "house"
        case .city: "building.2"
        case .unknown: "questionmark.circle"
        }
    }
}
