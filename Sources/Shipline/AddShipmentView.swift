import ShiplineCore
import SwiftUI

struct AddShipmentView: View {
    let store: ShipmentStore
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var label = ""
    @State private var merchant = ""
    @State private var orderID = ""
    @State private var destination: String?
    @State private var places = PlacesModel.shared
    @State private var chosenCarrier: Carrier?
    @State private var saving = false
    @State private var error: ShiplineAPIError?
    @State private var scanning = false
    @State private var choosingPhoto = false
    @State private var unreadableLabel = false
    @FocusState private var numberFocused: Bool

    private var isPending: Bool { number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedMerchant: String { merchant.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedOrderID: String { orderID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trackingNumber: TrackingNumber? { LabelScan.trackingNumber(fromPayload: number) ?? TrackingNumber(number) }
    private var outcome: ScanOutcome? { trackingNumber.map { ScanOutcome.classify($0, among: store.shipments) } }
    private var detected: Carrier? {
        if case .new(_, let carrier) = outcome { carrier } else { nil }
    }
    private var carrier: Carrier? { chosenCarrier ?? detected }
    private var canAdd: Bool {
        if isPending {
            return !trimmedLabel.isEmpty || !trimmedMerchant.isEmpty || !trimmedOrderID.isEmpty
        }
        return outcome?.canAdd == true && carrier != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Label", text: $label)
                    TextField("Tracking number (optional)", text: $number)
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
                if isPending {
                    Section {
                        TextField("Store (optional)", text: $merchant)
                        TextField("Order number (optional)", text: $orderID)
                            .autocorrectionDisabled()
                            .monospaced()
                        Picker("Destination", selection: $destination) {
                            Text("None").tag(String?.none)
                            ForEach(places.places.map(\.name), id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    }
                } else {
                    if case .tracked(let shipment) = outcome {
                        Section("Already tracking") {
                            NavigationLink(value: shipment) { ShipmentRow(shipment: shipment) }
                        }
                    }
                    if case .amazonNotSynced = outcome {
                        Section {
                            Button("Sync Amazon", systemImage: "arrow.triangle.2.circlepath") {
                                Task {
                                    await AmazonSyncer.shared.sync()
                                    await store.refresh()
                                }
                            }
                            .disabled(AmazonSyncer.shared.isSyncing)
                        }
                    }
                    Section {
                        Picker("Carrier", selection: Binding(get: { carrier }, set: { chosenCarrier = $0 })) {
                            Text("Choose").tag(Carrier?.none)
                            ForEach(ShiplineAPI.trackedCarriers, id: \.self) { Text($0.displayName).tag(Carrier?.some($0)) }
                        }
                    }
                }
                if let error {
                    Section { Text(error.message).foregroundStyle(.red) }
                }
            }
            .onChange(of: number) { unreadableLabel = false }
            .navigationTitle("Add Delivery")
            .inlineNavigationTitle()
            .navigationDestination(for: TrackedShipment.self) { ShipmentDetailView(store: store, shipmentID: $0.id) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await save() } }
                        .disabled(!canAdd || saving)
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
        } else if isPending {
            Text("Leave tracking blank for an item that hasn't shipped yet.")
        } else {
            switch outcome {
            case .new(_, let carrier?):
                Text("Looks like \(carrier.displayName).")
            case .amazonNotSynced:
                Text("An Amazon number Shipline doesn’t have yet. Amazon packages arrive through Amazon sync.")
            case .unsupported(_, let carrier):
                Label("A \(carrier.displayName) number. Shipline can’t track \(carrier.displayName) yet.", systemImage: "exclamationmark.triangle")
            case .new(_, nil), .tracked, nil:
                EmptyView()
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
        saving = true
        defer { saving = false }
        do {
            if isPending {
                try await store.add(AddShipmentRequest(label: label, merchant: merchant, orderID: orderID, destination: destination))
            } else {
                guard let trackingNumber, let carrier else { return }
                try await store.add(AddShipmentRequest(carrier: carrier, trackingNumber: trackingNumber, label: label))
            }
            dismiss()
        } catch {
            self.error = error
        }
    }
}
