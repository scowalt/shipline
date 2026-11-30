import ShiplineCore
import SwiftUI

struct AddShipmentView: View {
    let store: ShipmentStore
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var label = ""
    @State private var chosenCarrier: Carrier?
    @State private var saving = false
    @State private var error: ShiplineAPIError?
    @FocusState private var numberFocused: Bool

    private var trackingNumber: TrackingNumber? { TrackingNumber(number) }
    private var detected: Carrier? { trackingNumber.flatMap(CarrierDetector.detect) }
    private var carrier: Carrier? { chosenCarrier ?? detected.flatMap { ShiplineAPI.trackedCarriers.contains($0) ? $0 : nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tracking number", text: $number)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .monospaced()
                        .focused($numberFocused)
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { number = first }
                    }
                    TextField("Label (optional)", text: $label)
                } footer: {
                    if let detected {
                        Text("Looks like \(detected.displayName).")
                    }
                }
                Section {
                    Picker("Carrier", selection: Binding(get: { carrier }, set: { chosenCarrier = $0 })) {
                        Text("Choose").tag(Carrier?.none)
                        ForEach(ShiplineAPI.trackedCarriers, id: \.self) { Text($0.displayName).tag(Carrier?.some($0)) }
                    }
                }
                if let error {
                    Section { Text(error.message).foregroundStyle(.red) }
                }
            }
            .onAppear { numberFocused = true }
            .navigationTitle("Add Delivery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await save() } }
                        .disabled(trackingNumber == nil || carrier == nil || saving)
                }
            }
        }
    }

    private func save() async {
        guard let trackingNumber, let carrier else { return }
        saving = true
        defer { saving = false }
        do {
            try await store.add(AddShipmentRequest(carrier: carrier, trackingNumber: trackingNumber, label: label))
            dismiss()
        } catch {
            self.error = error
        }
    }
}
