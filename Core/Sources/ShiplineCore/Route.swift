import Foundation

public struct City: Hashable, Sendable {
    public var name: String
    public var state: String?

    public init(name: String, state: String? = nil) {
        self.name = name
        self.state = state
    }

    public var label: String { state.map { "\(name), \($0)" } ?? name }
}

public enum ScanPlace: Hashable, Sendable {
    case city(City)
    case packageRoom
    case none

    public init(location: String?) {
        let text = location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            self = .none
        } else if text.firstMatch(of: /^(?i)package room\b/) != nil {
            self = .packageRoom
        } else if let match = text.wholeMatch(of: /(.+?),\s*([A-Za-z]{2})\.?(?:\s+\d{5}(?:-\d{4})?)?(?:,?\s*(?:US|USA|United States))?/), let state = USState.code(match.2) {
            self = .city(City(name: Self.cased(match.1), state: state))
        } else if let match = text.wholeMatch(of: /(.+?)\s+([A-Z]{2})\s+(?:[A-Za-z&]+\s+)*(?i:center|facility|annex|hub|plant)/), let state = USState.code(match.2) {
            self = .city(City(name: Self.cased(match.1), state: state))
        } else if text.wholeMatch(of: /[A-Za-z][A-Za-z .'-]*/) != nil {
            self = .city(City(name: Self.cased(Substring(text))))
        } else {
            self = .none
        }
    }

    private static func cased(_ name: Substring) -> String {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: ", "))
        return trimmed == trimmed.uppercased() ? trimmed.capitalized : trimmed
    }
}

enum USState {
    private static let codes: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME", "MD",
        "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC",
        "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "DC", "PR", "GU", "VI", "AS", "MP",
    ]

    static func code(_ text: Substring) -> String? {
        let code = text.uppercased()
        return codes.contains(code) ? code : nil
    }
}

public enum StopPlace: Hashable, Sendable {
    case city(City)
    case place(Place)

    public var name: String {
        switch self {
        case .city(let city): city.name
        case .place(let place): place.name
        }
    }

    public var title: String {
        switch self {
        case .city(let city): city.label
        case .place(let place): place.name
        }
    }
}

public struct RouteStop: Hashable, Sendable {
    public var place: StopPlace
    public var firstScan: Date
    public var lastScan: Date

    public init(place: StopPlace, firstScan: Date, lastScan: Date) {
        self.place = place
        self.firstScan = firstScan
        self.lastScan = lastScan
    }
}

public struct GeocodeQuery: Codable, Hashable, Sendable {
    public var address: String
    public var near: String?

    public init(address: String, near: String? = nil) {
        self.address = address
        self.near = near
    }

    public var key: String {
        [address, near].compactMap(\.self).map(Self.normalized).joined(separator: " near ")
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).joined(separator: " ")
    }
}

public struct Route: Hashable, Sendable {
    public var stops: [RouteStop]
    public var destination: StopPlace?

    public init(stops: [RouteStop], destination: StopPlace?) {
        self.stops = stops
        self.destination = destination
    }

    public init(shipment: TrackedShipment, places: [Place]) {
        let destination = Self.destination(of: shipment, places: places)
        let scans = shipment.shipment.events
            .sorted { $0.occurredAt < $1.occurredAt }
            .map { ($0.occurredAt, ScanPlace(location: $0.location)) }
        let states = Self.knownStates(scans.map(\.1), destination: destination)
        var stops: [RouteStop] = []
        for (date, scan) in scans {
            let place: StopPlace
            switch scan {
            case .none:
                continue
            case .packageRoom:
                guard case .place = destination, let destination else { continue }
                place = destination
            case .city(var city):
                if city.state == nil { city.state = states[city.name.lowercased()] }
                place = .city(city)
            }
            if let index = stops.firstIndex(where: { $0.place == place }) {
                stops[index].lastScan = date
            } else {
                stops.append(RouteStop(place: place, firstScan: date, lastScan: date))
            }
        }
        self.init(stops: stops.enumerated().sorted { ($0.element.lastScan, $0.offset) < ($1.element.lastScan, $1.offset) }.map(\.element), destination: destination)
    }

    public var current: RouteStop? { stops.last }

    public var destinationPlace: Place? {
        if case .place(let place) = destination { return place }
        return nil
    }

    public var hasArrived: Bool { current != nil && current?.place == destination }

    public func query(for place: StopPlace) -> GeocodeQuery {
        switch place {
        case .city(let city) where city.state == nil:
            GeocodeQuery(address: city.label, near: destination.flatMap { $0 == place ? nil : query(for: $0).address })
        case .city(let city):
            GeocodeQuery(address: city.label)
        case .place(let place):
            GeocodeQuery(address: Self.geocodable(place.address))
        }
    }

    public var queries: [GeocodeQuery] {
        var seen: Set<GeocodeQuery> = []
        return (stops.map(\.place) + [destination].compactMap(\.self)).map(query(for:)).filter { seen.insert($0).inserted }
    }

    public func chip(metersToDestination: Double?) -> String? {
        guard let current else { return nil }
        if hasArrived { return "At \(current.place.title)" }
        guard destinationPlace != nil, let metersToDestination else { return current.place.title }
        return "\(current.place.title) · \(Distance.away(meters: metersToDestination))"
    }

    public func showsMap(status: DeliveryStatus) -> Bool {
        if status == .ordered && stops.isEmpty { return false }
        return !stops.isEmpty || (destination != nil && !status.isTerminal)
    }

    public func unscannedNotice(carrier: Carrier?) -> String? {
        guard stops.isEmpty, let destination, let carrier else { return nil }
        return "\(carrier.displayName) hasn't scanned it anywhere yet. It's going to \(destination.title)."
    }

    static func destination(of shipment: TrackedShipment, places: [Place]) -> StopPlace? {
        if let name = shipment.destination, let place = places.first(where: { $0.name == name }) { return .place(place) }
        guard let cityState = shipment.destinationCity else { return nil }
        if !shipment.destinationManual, let place = PlaceMatcher.place(forCity: cityState, in: places) { return .place(place) }
        if case .city(let city) = ScanPlace(location: cityState) { return .city(city) }
        return nil
    }

    private static func knownStates(_ scans: [ScanPlace], destination: StopPlace?) -> [String: String] {
        var cities: [City] = scans.compactMap { if case .city(let city) = $0 { city } else { nil } }
        switch destination {
        case .city(let city): cities.append(city)
        case .place(let place): if let name = place.address.city { cities.append(City(name: name, state: place.address.state)) }
        case nil: break
        }
        var states: [String: String] = [:]
        for city in cities {
            if let state = city.state { states[city.name.lowercased()] = state }
        }
        return states
    }

    static func geocodable(_ address: PostalAddress) -> String {
        guard let cityState = address.cityState else { return address.lines.joined(separator: ", ") }
        return [address.street, [cityState, address.zip].compactMap(\.self).joined(separator: " ")].compactMap(\.self).joined(separator: ", ")
    }
}

public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public func meters(to other: Coordinate) -> Double {
        let radians = { (degrees: Double) in degrees * .pi / 180 }
        let dLat = radians(other.latitude - latitude)
        let dLon = radians(other.longitude - longitude)
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(radians(latitude)) * cos(radians(other.latitude)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_008.8 * asin(min(1, a.squareRoot()))
    }
}

public enum Distance {
    public static func away(meters: Double) -> String {
        let miles = meters / 1_609.344
        return miles < 1 ? "under 1 mi away" : "\(Int(miles.rounded()).formatted()) mi away"
    }
}
