import ShiplineCore
import SwiftUI

struct ShipmentDetailView: View {
    let shipment: TrackedShipment

    var body: some View {
        List {
            Section {
                StatusBadge(status: shipment.status).font(.title3)
                LabeledContent("Carrier", value: shipment.carrier.displayName)
                LabeledContent("Tracking number") {
                    Text(shipment.trackingNumber.value).textSelection(.enabled).monospaced()
                }
                if let error = shipment.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section("Timeline") {
                if shipment.shipment.timeline.isEmpty {
                    Text("The carrier hasn't reported this package yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(shipment.shipment.timeline.enumerated()), id: \.offset) { _, event in
                    TimelineRow(event: event)
                }
            }
        }
        .navigationTitle(shipment.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TimelineRow: View {
    let event: TrackingEvent

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: event.status.symbol)
                .foregroundStyle(event.status.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary)
                if let location = event.location {
                    Text(location).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(event.occurredAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
