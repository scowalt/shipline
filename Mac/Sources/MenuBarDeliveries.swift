import ShiplineCore
import SwiftUI

struct MenuBarLabel: View {
    let store: ShipmentStore

    private var arrivingToday: Int {
        store.active.count { $0.status != .ordered && $0.arrival() == .inDays(0) }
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

struct MenuBarDeliveries: View {
    let store: ShipmentStore
    var scrolls = true
    @Environment(\.openWindow) private var openWindow
    @State private var noticeDate = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = store.state.notice(now: noticeDate) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            footer
        }
        .frame(width: 360)
        .task {
            noticeDate = .now
            guard store.isStale else { return }
            async let placesSynced: Void = PlacesModel.shared.sync()
            await store.refreshIfStale()
            await placesSynced
        }
        .onChange(of: store.state) { noticeDate = .now }
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .loading where store.shipments.isEmpty:
            ProgressView().frame(maxWidth: .infinity).padding(24)
        case .unavailable(let error) where store.shipments.isEmpty:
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

    private var layout: some View {
        let sorted = byArrival(store.active)
        let today = sorted.filter { $0.status != .ordered && $0.arrival() == .inDays(0) }
        let later = sorted.filter { $0.status == .ordered || $0.arrival() != .inDays(0) }
        return VStack(alignment: .leading, spacing: 8) {
            if !today.isEmpty {
                sectionHeader("Today")
                ForEach(today) { ShipmentRow(shipment: $0).padding(.horizontal, 12) }
                Divider().padding(.horizontal, 12)
                sectionHeader("Later")
            }
            VStack(spacing: 2) {
                ForEach(later) { CompactRow(shipment: $0) }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
    }

    private var footer: some View {
        HStack {
            Button("Open Shipline", systemImage: "macwindow") {
                let menu = NSApplication.shared.keyWindow
                openWindow(id: ShiplineMacApp.mainWindow)
                NSApplication.shared.activate()
                menu?.close()
            }
            .keyboardShortcut("o")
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
        shipments.sorted { rank($0) < rank($1) }
    }

    private func rank(_ shipment: TrackedShipment) -> (Int, Int) {
        let pending = shipment.isNotYetShipped ? 1 : 0
        if shipment.status == .ordered {
            if case .inDays(let days) = shipment.arrival(), days > 0 { return (days, pending) }
            return (1_000, pending)
        }
        let primary = switch shipment.arrival() {
        case .readyForPickup: -2
        case .overdue: -1
        case .inDays(let days): days
        case .unknown: 1_000
        case .delivered: 2_000
        }
        return (primary, pending)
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
        .help([shipment.sourceDisplayName, shipment.latestEvent?.summary].compactMap(\.self).joined(separator: " · "))
    }

    private var arrivalText: String {
        if shipment.status == .ordered {
            if case .inDays(let days) = shipment.arrival(), days > 0 {
                return days == 1 ? "1 day" : "\(days) days"
            }
            return "ordered"
        }
        switch shipment.arrival() {
        case .readyForPickup: return shipment.pickup?.summary ?? "pickup"
        case .inDays(0): return "today"
        case .inDays(1): return "1 day"
        case .inDays(let days): return "\(days) days"
        case .delivered: return "delivered"
        case .overdue: return "late"
        case .unknown: return "—"
        }
    }
}
