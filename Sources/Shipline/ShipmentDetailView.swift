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
    @State private var attachingTracking = false
    @State private var currentID: String?

    private var activeID: String { currentID ?? shipmentID }

    var body: some View {
        if let shipment = store.shipments.first(where: { $0.id == activeID }) {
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

    private static func orderHost(for url: URL) -> String {
        guard let host = url.host(), !host.isEmpty else { return "Open" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func choose(_ destination: String?) {
        let targetID = activeID
        saving = true
        Task {
            do {
                try await store.setDestination(destination, for: targetID)
                failure = nil
            } catch {
                failure = (error as? ShiplineAPIError)?.message ?? error.localizedDescription
            }
            saving = false
        }
    }

    private func archive(_ archived: Bool) {
        let targetID = activeID
        saving = true
        Task {
            do {
                try await store.setArchived(archived, for: targetID)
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
                if let merchant = shipment.merchant {
                    LabeledContent("Store", value: merchant)
                }
                if let carrier = shipment.carrier {
                    LabeledContent("Carrier", value: carrier.displayName)
                }
                if let trackingNumber = shipment.trackingNumber {
                    LabeledContent("Tracking number") {
                        Text(trackingNumber.value).textSelection(.enabled).monospaced()
                    }
                }
                ForEach(shipment.orderIDs, id: \.self) { order in
                    LabeledContent(shipment.orderIDs.count == 1 ? "Order" : "Orders") {
                        Text(order).textSelection(.enabled).monospaced()
                    }
                }
                if let orderURL = shipment.orderURL {
                    Link(destination: orderURL) {
                        HStack {
                            Text("Order page").foregroundStyle(.primary)
                            Spacer()
                            Text(Self.orderHost(for: orderURL))
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
                if shipment.isNotYetShipped {
                    Button("Add Tracking Number", systemImage: "barcode.viewfinder") {
                        attachingTracking = true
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
                let itemHeader = shipment.isNotYetShipped
                    ? (shipment.items.count == 1 ? "Item in this order" : "Items in this order")
                    : (shipment.items.count == 1 ? "Item in this package" : "Items in this package")
                Section(itemHeader) {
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
                    Text(shipment.isNotYetShipped ? "Waiting for the store to ship this order." : "The carrier hasn't reported this package yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(shipment.shipment.timeline.enumerated()), id: \.offset) { _, event in
                    TimelineRow(event: event)
                }
            }
        }
        .navigationTitle(shipment.title)
        .inlineNavigationTitle()
        .sheet(isPresented: $attachingTracking) {
            AttachTrackingView(store: store, shipmentID: shipment.id) { updated in
                if updated.id != activeID { currentID = updated.id }
            }
        }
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

private struct AttachTrackingView: View {
    let store: ShipmentStore
    let shipmentID: String
    let onAttached: (TrackedShipment) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var chosenCarrier: Carrier?
    @State private var saving = false
    @State private var error: ShiplineAPIError?
    @State private var scanning = false
    @State private var choosingPhoto = false
    @State private var unreadableLabel = false
    @FocusState private var numberFocused: Bool

    private static let attachableCarriers = ShiplineAPI.trackedCarriers + [.amazon]

    private var trackingNumber: TrackingNumber? { LabelScan.trackingNumber(fromPayload: number) ?? TrackingNumber(number) }
    private var detected: Carrier? { trackingNumber.flatMap(CarrierDetector.detect) }
    private var supportedDetected: Carrier? { detected.flatMap { Self.attachableCarriers.contains($0) ? $0 : nil } }
    private var carrier: Carrier? { chosenCarrier ?? supportedDetected }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tracking number", text: $number)
                        .capitalization(.characters)
                        .autocorrectionDisabled()
                        .monospaced()
                        .focused($numberFocused)
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { fill(first) }
                    }
                    scanButton
                } footer: {
                    footer
                }
                Section {
                    Picker("Carrier", selection: Binding(get: { carrier }, set: { chosenCarrier = $0 })) {
                        Text("Choose").tag(Carrier?.none)
                        ForEach(Self.attachableCarriers, id: \.self) { Text($0.displayName).tag(Carrier?.some($0)) }
                    }
                }
                if let error {
                    Section { Text(error.message).foregroundStyle(.red) }
                }
            }
            .onAppear { numberFocused = true }
            .onChange(of: number) { unreadableLabel = false }
            .navigationTitle("Add Tracking Number")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(trackingNumber == nil || carrier == nil || saving)
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $scanning) { LabelScannerView { fill($0.value) } }
            #endif
            .fileImporter(isPresented: $choosingPhoto, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { Task { await read(url) } }
            }
        }
    }

    @ViewBuilder private var scanButton: some View {
        #if os(iOS)
        if LabelScannerView.isSupported || LabelImageReader.launchImage != nil {
            Button("Scan Label", systemImage: "barcode.viewfinder") { scan() }
        }
        #else
        Button("Choose Label Photo…", systemImage: "photo") { scan() }
        #endif
    }

    @ViewBuilder private var footer: some View {
        if unreadableLabel {
            Text("No tracking number found on that label.")
        } else if let detected {
            if Self.attachableCarriers.contains(detected) {
                Text("Looks like \(detected.displayName).")
            } else {
                Label("A \(detected.displayName) number. Shipline can’t track \(detected.displayName) yet.", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func scan() {
        if let image = LabelImageReader.launchImage {
            Task { await read(image) }
            return
        }
        #if os(iOS)
        scanning = true
        #else
        choosingPhoto = true
        #endif
    }

    private func read(_ image: URL) async {
        let scoped = image.startAccessingSecurityScopedResource()
        defer { if scoped { image.stopAccessingSecurityScopedResource() } }
        guard let found = try? await LabelImageReader.trackingNumber(in: image) else {
            unreadableLabel = true
            return
        }
        fill(found.value)
    }

    private func fill(_ text: String) {
        number = LabelScan.trackingNumber(fromPayload: text)?.value ?? text
        chosenCarrier = nil
        unreadableLabel = false
        numberFocused = false
    }

    private func save() async {
        guard let trackingNumber, let carrier else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await store.attachTracking(carrier: carrier, trackingNumber: trackingNumber, for: shipmentID)
            onAttached(updated)
            dismiss()
        } catch {
            self.error = error
        }
    }
}
