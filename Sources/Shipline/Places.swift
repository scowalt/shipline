import Observation
import ShiplineCore
import ShiplineKit
import SwiftUI

@Observable
final class PlacesModel {
    static let shared = PlacesModel()

    private(set) var places: [Place]
    private(set) var saveError: String?
    private let store: PlaceStore

    init(store: PlaceStore = PlaceStore()) {
        self.store = store
        places = store.load()
    }

    func upsert(_ place: Place) {
        if let index = places.firstIndex(where: { $0.id == place.id }) {
            places[index] = place
        } else {
            places.append(place)
        }
        persist()
    }

    func delete(at offsets: IndexSet) {
        places.remove(atOffsets: offsets)
        persist()
    }

    func move(from source: IndexSet, to destination: Int) {
        places.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    private func persist() {
        do {
            try store.save(places)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}

struct SettingsView: View {
    @State private var places = PlacesModel.shared
    @State private var editing: Place?

    var body: some View {
        List {
            Section {
                ForEach(places.places) { place in
                    Button { editing = place } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundStyle(.primary)
                            Text(place.address.cityState ?? "No city, state and ZIP").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { places.delete(at: $0) }
                .onMove { places.move(from: $0, to: $1) }
                Button("Add Place", systemImage: "plus") { editing = Place(name: "", address: PostalAddress(lines: [])) }
            } header: {
                Text("Places")
            } footer: {
                Text(places.saveError ?? "Places stay on this iPhone. Shipline's server only sees a place's name.")
            }
            Section {
                NavigationLink { AmazonView() } label: { Label("Amazon", systemImage: "cart") }
            }
        }
        .navigationTitle("Settings")
        #if os(iOS)
        .toolbar { EditButton() }
        #endif
        .sheet(item: $editing) { place in
            PlaceEditor(place: place) { places.upsert($0) }
        }
    }
}

struct PlaceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    private let id: UUID
    private let isNew: Bool
    private let save: (Place) -> Void

    init(place: Place, save: @escaping (Place) -> Void) {
        _name = State(initialValue: place.name)
        _address = State(initialValue: place.address.text)
        id = place.id
        isNew = !PlacesModel.shared.places.contains { $0.id == place.id }
        self.save = save
    }

    private var parsed: PostalAddress { PostalAddress(text: address) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Home", text: $name)
                }
                Section {
                    TextEditor(text: $address)
                        .frame(minHeight: 110)
                        .capitalization(.words)
                        .autocorrectionDisabled()
                } header: {
                    Text("Address")
                } footer: {
                    if parsed.street != nil, let city = parsed.cityState, let zip = parsed.zip {
                        Text("Matches orders shipped to \(parsed.street ?? ""), \(city) \(zip).")
                    } else {
                        Text("One line per row, ending with City, ST ZIP. Shipline matches orders by street and ZIP.")
                    }
                }
            }
            .navigationTitle(isNew ? "New Place" : "Edit Place")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(Place(id: id, name: trimmedName, address: parsed))
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty || trimmedName.count > Place.maxNameLength)
                }
            }
        }
    }
}
