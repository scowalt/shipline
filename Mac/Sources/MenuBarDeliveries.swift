import ShiplineCore
import SwiftUI

struct MenuBarLabel: View {
    let store: ShipmentStore

    private var arrivingToday: Int {
        store.active.count { $0.arrival() == .inDays(0) }
    }

    var body: some View {
        if arrivingToday > 0 {
            Label("\(arrivingToday)", systemImage: "truck.box.fill")
                .labelStyle(.titleAndIcon)
        } else {
            Image(systemName: "shippingbox")
        }
    }
}

enum MenuLayout: String {
    case compact = "A"
    case grouped = "B"
    case today = "C"

    static var current: MenuLayout {
        UserDefaults.standard.string(forKey: "menuLayout").flatMap(MenuLayout.init(rawValue:)) ?? .compact
    }
}

struct MenuBarDeliveries: View {
    let store: ShipmentStore
    var scrolls = true
    @State private var places = PlacesModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            footer
        }
        .frame(width: 360)
        .task { await store.refresh() }
    }

    @ViewBuilder private var content: some View {
        switch store.load {
        case .loading where store.shipments.isEmpty:
            ProgressView().frame(maxWidth: .infinity).padding(24)
        case .failed(let error) where store.shipments.isEmpty:
            Label(error.message, systemImage: "wifi.exclamationmark")
                .foregroundStyle(.secondary)
                .padding(16)
        default:
            if store.active.isEmpty {
                Label("No deliveries", systemImage: "shippingbox")
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else {
                if scrolls {
                    ScrollView {
                        layout.padding(.vertical, 8)
                    }
                    .frame(maxHeight: 480)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    layout.padding(.vertical, 8)
                }
            }
        }
    }

    @ViewBuilder private var layout: some View {
        switch MenuLayout.current {
        case .compact:
            VStack(spacing: 2) {
                ForEach(byArrival(store.active)) { CompactRow(shipment: $0) }
            }
        case .grouped:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(DeliveryGroups.sections(store.active, places: places.places)) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(section.title, systemImage: section.kind.symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        ForEach(section.shipments) { ShipmentRow(shipment: $0).padding(.horizontal, 12) }
                    }
                }
            }
        case .today:
            let sorted = byArrival(store.active)
            let today = sorted.filter { $0.arrival() == .inDays(0) }
            let later = sorted.filter { $0.arrival() != .inDays(0) }
            VStack(alignment: .leading, spacing: 8) {
                if !today.isEmpty {
                    Text("Today").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 12)
                    ForEach(today) { ShipmentRow(shipment: $0).padding(.horizontal, 12) }
                    Divider().padding(.horizontal, 12)
                }
                Text("Later").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 12)
                VStack(spacing: 2) {
                    ForEach(later) { CompactRow(shipment: $0) }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                .keyboardShortcut("r")
            Spacer()
            Button("Quit", systemImage: "power") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func byArrival(_ shipments: [TrackedShipment]) -> [TrackedShipment] {
        shipments.sorted { rank($0.arrival()) < rank($1.arrival()) }
    }

    private func rank(_ arrival: Arrival) -> Int {
        switch arrival {
        case .overdue: -1
        case .inDays(let days): days
        case .unknown: 1_000
        case .delivered: 2_000
        }
    }
}

struct CompactRow: View {
    let shipment: TrackedShipment

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: shipment.status.symbol)
                .foregroundStyle(shipment.status.tint)
                .frame(width: 18)
            Text(shipment.title).lineLimit(1)
            Spacer(minLength: 8)
            Text(arrivalText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .help([shipment.carrier.displayName, shipment.latestEvent?.summary].compactMap(\.self).joined(separator: " · "))
    }

    private var arrivalText: String {
        switch shipment.arrival() {
        case .inDays(0): "today"
        case .inDays(1): "1 day"
        case .inDays(let days): "\(days) days"
        case .delivered: "delivered"
        case .overdue: "late"
        case .unknown: "—"
        }
    }
}
