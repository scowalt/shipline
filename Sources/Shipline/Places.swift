import Observation
import ShiplineCore
import ShiplineKit
import SwiftUI

@Observable
final class PlacesModel {
    static let shared = DemoShipmentSource.isActive ? PlacesModel(demo: [SampleShipments.home]) : PlacesModel()

    private static let joinedKey = "placesJoinedSharedList"
    private static let unsentKey = "placesHaveUnsentChanges"

    private(set) var places: [Place]
    private(set) var saveError: String?
    private(set) var syncError: String?
    private let store: PlaceStore
    private let service: ShipmentService
    private let defaults: UserDefaults
    private var syncing: Task<Void, Never>?
    private let isDemo: Bool

    init(store: PlaceStore = PlaceStore(), service: ShipmentService = ShipmentService(), defaults: UserDefaults = AppGroup.defaults) {
        self.store = store
        self.service = service
        self.defaults = defaults
        places = store.load()
        isDemo = false
    }

    private init(demo places: [Place]) {
        store = PlaceStore()
        service = ShipmentService()
        defaults = AppGroup.defaults
        self.places = places
        isDemo = true
    }

    func upsert(_ place: Place) {
        if let index = places.firstIndex(where: { $0.id == place.id }) {
            places[index] = place
        } else {
            places.append(place)
        }
        changed()
    }

    func delete(at offsets: IndexSet) {
        places.remove(atOffsets: offsets)
        changed()
    }

    func move(from source: IndexSet, to destination: Int) {
        places.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    func sync() async {
        guard !isDemo else { return }
        let previous = syncing
        let next = Task {
            await previous?.value
            await exchange()
        }
        syncing = next
        await next.value
    }

    private func changed() {
        guard !isDemo else { return }
        persist()
        defaults.set(true, forKey: Self.unsentKey)
        Task { await sync() }
    }

    private func exchange() async {
        let joined = defaults.bool(forKey: Self.joinedKey)
        do {
            if joined, defaults.bool(forKey: Self.unsentKey) {
                let sent = places
                _ = try await service.replacePlaces(sent)
                if places == sent { defaults.set(false, forKey: Self.unsentKey) }
            } else {
                let server = try await service.places()
                let shared = joined ? server : PlaceList.joining(server: server, local: places)
                let stored = shared == server ? server : try await service.replacePlaces(shared)
                defaults.set(true, forKey: Self.joinedKey)
                if !joined || !defaults.bool(forKey: Self.unsentKey) {
                    if !joined { defaults.set(false, forKey: Self.unsentKey) }
                    places = stored
                    persist()
                }
            }
            syncError = nil
        } catch {
            syncError = "Couldn't sync places with Shipline: \(error.message)"
        }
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
                Text(places.saveError ?? places.syncError ?? "Places sync to every device through Shipline's server, addresses included.")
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
