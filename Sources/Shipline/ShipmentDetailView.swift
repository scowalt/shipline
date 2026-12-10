import ShiplineCore
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

struct PickupQRCode: View {
    let image: CGImage

    init?(payload: String) {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        self.image = image
    }

    var body: some View {
        Image(decorative: image, scale: 1)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: 220, height: 220)
            .padding(12)
            .background(.white, in: .rect(cornerRadius: 8))
            .accessibilityLabel("Package room QR code")
    }
}

struct ShipmentDetailView: View {
    let store: ShipmentStore
    let shipmentID: String
    @State private var places = PlacesModel.shared
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        if let shipment = store.shipments.first(where: { $0.id == shipmentID }) {
            details(shipment)
        } else {
            ContentUnavailableView("Delivery Not Found", systemImage: "shippingbox")
        }
    }

    private func destinationChoices(_ shipment: TrackedShipment) -> [String] {
        var names = places.places.map(\.name)
        if let current = shipment.destination, !names.contains(current) { names.append(current) }
        return names
    }

    private func choose(_ destination: String?) {
        saving = true
        Task {
            do {
                try await store.setDestination(destination, for: shipmentID)
                failure = nil
            } catch {
                failure = (error as? ShiplineAPIError)?.message ?? error.localizedDescription
            }
            saving = false
        }
    }

    private func archive(_ archived: Bool) {
        saving = true
        Task {
            do {
                try await store.setArchived(archived, for: shipmentID)
                failure = nil
            } catch {
                failure = (error as? ShiplineAPIError)?.message ?? error.localizedDescription
            }
            saving = false
        }
    }

    private func details(_ shipment: TrackedShipment) -> some View {
        let route = Route(shipment: shipment, places: places.places)
        return List {
            if route.showsMap(status: shipment.status) {
                Section {
                    RouteCard(route: route, shipment: shipment).listRowInsets(EdgeInsets())
                }
            }
            Section {
                StatusBadge(status: shipment.status).font(.title3)
                if let estimate = shipment.upcomingEstimate {
                    LabeledContent("Arriving") {
                        Text([estimate.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), shipment.deliveryWindow()].compactMap(\.self).joined(separator: " · "))
                    }
                }
                LabeledContent("Carrier", value: shipment.carrier.displayName)
                LabeledContent("Tracking number") {
                    Text(shipment.trackingNumber.value).textSelection(.enabled).monospaced()
                }
                ForEach(shipment.orderIDs, id: \.self) { order in
                    LabeledContent(shipment.orderIDs.count == 1 ? "Order" : "Orders") {
                        Text(order).textSelection(.enabled).monospaced()
                    }
                }
                if let error = shipment.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            if shipment.hasDeliveryPhoto {
                DeliveryPhotoSection(store: store, shipmentID: shipment.id)
            }
            if !shipment.items.isEmpty {
                Section(shipment.items.count == 1 ? "Item in this package" : "Items in this package") {
                    ForEach(shipment.items, id: \.self) { item in
                        ItemRow(title: item, image: shipment.itemImages[item])
                    }
                }
            }
            if let pickup = shipment.pickup {
                Section("Pickup") {
                    LabeledContent("Room", value: pickup.room)
                    if let location = pickup.location {
                        LabeledContent("Location", value: location)
                    }
                    if let pin = pickup.pin {
                        LabeledContent("PIN") {
                            Text(pin).font(.title2.monospaced().bold()).textSelection(.enabled)
                        }
                    }
                    if let payload = pickup.qrPayload, let code = PickupQRCode(payload: payload) {
                        code.frame(maxWidth: .infinity)
                    }
                    LabeledContent("Ready since") {
                        Text(pickup.readyAt, format: .dateTime.month().day().hour().minute())
                    }
                }
            }
            Section {
                Picker("Destination", selection: Binding(get: { shipment.destination }, set: { choose($0) })) {
                    Text("None").tag(String?.none)
                    ForEach(destinationChoices(shipment), id: \.self) { Text($0).tag(Optional($0)) }
                }
                .disabled(saving)
                if let city = shipment.destinationCity {
                    LabeledContent("Carrier destination", value: city)
                }
            } footer: {
                if let failure {
                    Text(failure).foregroundStyle(.red)
                } else if shipment.destinationManual {
                    Text("Chosen by hand. Amazon sync won't change it.")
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
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(shipment.isArchived ? "Restore" : "Mark Done", systemImage: shipment.isArchived ? "arrow.uturn.backward" : "checkmark.circle") {
                    archive(!shipment.isArchived)
                }
                .disabled(saving)
            }
        }
    }
}

private struct DeliveryPhotoSection: View {
    let store: ShipmentStore
    let shipmentID: String
    @State private var image: CGImage?
    @State private var failure: String?

    var body: some View {
        Section("Delivery photo") {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: 420)
                    .accessibilityLabel("Photo the driver took at delivery")
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: shipmentID) { await load() }
    }

    private func load() async {
        do throws(ShiplineAPIError) {
            let photo = try await store.deliveryPhoto(for: shipmentID)
            guard let decoded = Self.decode(photo.data) else {
                failure = "Shipline couldn't read the delivery photo."
                return
            }
            image = decoded
            failure = nil
        } catch {
            failure = error.message
        }
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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

private struct ItemRow: View {
    let title: String
    let image: URL?

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: image) { picture in
                picture.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "shippingbox").foregroundStyle(.secondary)
            }
            .frame(width: 56, height: 56)
            .background(.white, in: .rect(cornerRadius: 8))
            Text(title).font(.subheadline).lineLimit(3)
        }
    }
}
