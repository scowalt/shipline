import Foundation

public struct PostalAddress: Codable, Hashable, Sendable {
    public var lines: [String]
    public var street: String?
    public var city: String?
    public var state: String?
    public var zip: String?

    public init(lines: [String]) {
        self.lines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let cityLine = self.lines.lastIndex { Self.cityStateZip($0) != nil }
        if let cityLine, let parts = Self.cityStateZip(self.lines[cityLine]) {
            city = parts.city
            state = parts.state
            zip = parts.zip
            let before = self.lines[..<cityLine]
            street = before.firstIndex { $0.first?.isNumber == true }.map { before[$0...].joined(separator: " ") } ?? before.last
        } else {
            street = self.lines.first { $0.first?.isNumber == true }
        }
    }

    public init(text: String) {
        self.init(lines: text.components(separatedBy: .newlines))
    }

    public var text: String { lines.joined(separator: "\n") }

    public var cityState: String? {
        guard let city, let state else { return nil }
        return "\(city), \(state)"
    }

    static func cityStateZip(_ line: String) -> (city: String, state: String, zip: String)? {
        guard let match = line.firstMatch(of: /^(.+?),?\s+([A-Za-z]{2})\.?\s+(\d{5})(?:-?\d{4})?(?:\s*,?\s*(?:US|USA|United States))?$/) else { return nil }
        return (String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: ", ")), String(match.2).uppercased(), String(match.3))
    }
}

public struct Place: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var address: PostalAddress

    public init(id: UUID = UUID(), name: String, address: PostalAddress) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.address = address
    }

    public static let maxNameLength = 60
}

public enum PlaceMatcher {
    private static let words: [String: String] = [
        "street": "st", "avenue": "ave", "av": "ave", "road": "rd", "drive": "dr", "boulevard": "blvd", "lane": "ln",
        "court": "ct", "place": "pl", "terrace": "ter", "parkway": "pkwy", "highway": "hwy", "circle": "cir", "square": "sq",
        "north": "n", "south": "s", "east": "e", "west": "w", "northeast": "ne", "northwest": "nw", "southeast": "se", "southwest": "sw",
        "apartment": "#", "apt": "#", "unit": "#", "suite": "#", "ste": "#", "number": "#", "no": "#",
    ]

    public static func normalizedStreet(_ street: String) -> String {
        let spaced = street.lowercased()
            .replacingOccurrences(of: "#", with: " # ")
            .map { $0.isLetter || $0.isNumber || $0 == "#" ? $0 : " " }
        let tokens = String(spaced).split(separator: " ").map { words[String($0)] ?? String($0) }
        var collapsed: [String] = []
        for token in tokens where !(token == "#" && collapsed.last == "#") {
            collapsed.append(token)
        }
        return collapsed.joined(separator: " ").replacingOccurrences(of: "# ", with: "#")
    }

    static func key(_ address: PostalAddress) -> String? {
        guard let street = address.street, let zip = address.zip else { return nil }
        return normalizedStreet(street).replacingOccurrences(of: " ", with: "") + "|" + zip
    }

    public static func place(for shipTo: PostalAddress, in places: [Place]) -> Place? {
        guard let key = key(shipTo) else { return nil }
        return places.first { Self.key($0.address) == key }
    }

    public static func place(forCity cityState: String, in places: [Place]) -> Place? {
        let wanted = normalizedCity(cityState)
        let matches = places.filter { $0.address.cityState.map(normalizedCity) == wanted }
        return matches.count == 1 ? matches[0] : nil
    }

    static func normalizedCity(_ cityState: String) -> String {
        String(cityState.lowercased().map { $0.isLetter ? $0 : " " }).split(separator: " ")
            .map { cityWords[String($0)] ?? String($0) }
            .joined(separator: " ")
    }

    private static let cityWords: [String: String] = [
        "st": "saint", "ste": "sainte", "mt": "mount", "ft": "fort", "pt": "point",
    ]
}

public struct DeliverySection: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable {
        case place
        case city
        case unknown
    }

    public var kind: Kind
    public var title: String
    public var shipments: [TrackedShipment]

    public var id: String { "\(kind)|\(title)" }
}

public enum DeliveryGroups {
    public static let unknownTitle = "Unknown"

    public static func destination(of shipment: TrackedShipment, places: [Place]) -> (DeliverySection.Kind, String) {
        if let name = shipment.destination { return (.place, name) }
        if let city = shipment.destinationCity {
            if !shipment.destinationManual, let place = PlaceMatcher.place(forCity: city, in: places) { return (.place, place.name) }
            return (.city, city)
        }
        return (.unknown, unknownTitle)
    }

    public static func sections(_ shipments: [TrackedShipment], places: [Place]) -> [DeliverySection] {
        var order: [String: Int] = [:]
        for (index, place) in places.enumerated() where order[place.name] == nil { order[place.name] = index }
        var grouped: [DeliverySection] = []
        for shipment in shipments {
            let (kind, title) = destination(of: shipment, places: places)
            if let index = grouped.firstIndex(where: { $0.kind == kind && $0.title == title }) {
                grouped[index].shipments.append(shipment)
            } else {
                grouped.append(DeliverySection(kind: kind, title: title, shipments: [shipment]))
            }
        }
        for index in grouped.indices {
            let active = grouped[index].shipments.filter { !$0.status.isTerminal }
            let done = grouped[index].shipments.filter { $0.status.isTerminal }
            grouped[index].shipments = stableSorted(active, by: expectedOrder) + stableSorted(done, by: deliveredOrder)
        }
        return grouped.sorted { a, b in
            let rank = { (s: DeliverySection) -> Int in
                switch s.kind {
                case .place: 0
                case .city: 1
                case .unknown: 2
                }
            }
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if a.kind == .place {
                let x = order[a.title] ?? Int.max
                let y = order[b.title] ?? Int.max
                if x != y { return x < y }
            }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    static func expectedOrder(_ a: TrackedShipment, _ b: TrackedShipment) -> Bool {
        let key = { (s: TrackedShipment) -> Date in
            switch s.status {
            case .readyForPickup, .outForDelivery: return .distantPast
            default: return s.shipment.estimate?.day ?? .distantFuture
            }
        }
        return (key(a), a.isNotYetShipped ? 1 : 0) < (key(b), b.isNotYetShipped ? 1 : 0)
    }

    private static func deliveredOrder(_ a: TrackedShipment, _ b: TrackedShipment) -> Bool {
        let key = { (s: TrackedShipment) -> Date in
            if case .delivered(let at) = s.status { return at }
            return .distantPast
        }
        return key(a) > key(b)
    }

    static func stableSorted(_ shipments: [TrackedShipment], by before: (TrackedShipment, TrackedShipment) -> Bool) -> [TrackedShipment] {
        shipments.enumerated().sorted { x, y in
            if before(x.element, y.element) { return true }
            if before(y.element, x.element) { return false }
            return x.offset < y.offset
        }.map(\.element)
    }
}

public struct PlaceList: Codable, Hashable, Sendable {
    public var places: [Place]

    public init(places: [Place]) {
        self.places = places
    }

    private struct Wire: Codable {
        var id: UUID
        var name: String
        var addressLines: [String]

        enum CodingKeys: String, CodingKey {
            case id, name
            case addressLines = "address_lines"
        }
    }

    enum CodingKeys: String, CodingKey {
        case places
    }

    public init(from decoder: any Decoder) throws {
        let wire = try decoder.container(keyedBy: CodingKeys.self).decode([Wire].self, forKey: .places)
        places = wire.map { Place(id: $0.id, name: $0.name, address: PostalAddress(lines: $0.addressLines)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(places.map { Wire(id: $0.id, name: $0.name, addressLines: $0.address.lines) }, forKey: .places)
    }

    public static func joining(server: [Place], local: [Place]) -> [Place] {
        server + local.filter { mine in !server.contains { $0.id == mine.id } }
    }
}
