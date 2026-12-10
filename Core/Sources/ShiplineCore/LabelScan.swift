public enum LabelScan {
    private static let groupSeparator: Character = "\u{1D}"
    private static let uspsRoutingPrefix = "420"

    public static func trackingNumber(fromPayload raw: String) -> TrackingNumber? {
        let words = raw.split(separator: " ")
        return words.indices.lazy.compactMap { cleaned(words[$0...].joined(separator: " ")) }.first
    }

    private static func cleaned(_ raw: String) -> TrackingNumber? {
        guard let number = TrackingNumber(withoutRoutingSegment(raw)) else { return nil }
        let text = number.value
        let code = uspsPackageCode(inRoutingBarcode: text) ?? fedExTrackingNumber(inBarcode: text) ?? text
        guard let result = TrackingNumber(code), !CarrierDetector.candidates(for: result).isEmpty else { return nil }
        return result
    }

    public static func best(_ payloads: [String]) -> TrackingNumber? {
        payloads
            .compactMap(trackingNumber(fromPayload:))
            .enumerated()
            .min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?
            .element
    }

    static func uspsPackageCode(inRoutingBarcode digits: String) -> String? {
        guard digits.hasPrefix(uspsRoutingPrefix), digits.allSatisfy(\.isNumber) else { return nil }
        return [9, 5]
            .map { String(digits.dropFirst(uspsRoutingPrefix.count + $0)) }
            .first(where: CarrierDetector.isUSPSPackageCode)
    }

    static func fedExTrackingNumber(inBarcode digits: String) -> String? {
        guard digits.count == 34, digits.allSatisfy(\.isNumber), digits.hasPrefix("96") || digits.first != "9" else { return nil }
        let checked = digits.suffix(14).compactMap(\.wholeNumberValue)
        let weights = [1, 7, 3, 1, 7, 3, 1, 7, 3, 1, 7, 3, 1]
        let sum = zip(checked.dropLast(), weights).reduce(0) { $0 + $1.0 * $1.1 }
        guard sum % 11 % 10 == checked.last else { return nil }
        return String(digits.suffix(12))
    }

    private static func withoutRoutingSegment(_ raw: String) -> String {
        let segments = raw.split(separator: groupSeparator, omittingEmptySubsequences: true)
        guard segments.count > 1, segments[0].hasPrefix(uspsRoutingPrefix) else { return raw }
        return segments.dropFirst().joined()
    }

    private static func rank(_ number: TrackingNumber) -> Int {
        switch CarrierDetector.detect(number) {
        case let carrier? where ShiplineAPI.trackedCarriers.contains(carrier): 0
        case .amazon?: 1
        default: 2
        }
    }
}

public enum ScanOutcome: Hashable, Sendable {
    case new(TrackingNumber, Carrier?)
    case tracked(TrackedShipment)
    case amazonNotSynced(TrackingNumber)
    case unsupported(TrackingNumber, Carrier)

    public static func classify(_ number: TrackingNumber, among shipments: [TrackedShipment]) -> ScanOutcome {
        if let known = shipments.first(where: { $0.trackingNumber == number }) { return .tracked(known) }
        switch CarrierDetector.detect(number) {
        case .amazon?: return .amazonNotSynced(number)
        case let carrier? where !ShiplineAPI.trackedCarriers.contains(carrier): return .unsupported(number, carrier)
        case let carrier: return .new(number, carrier)
        }
    }

    public var canAdd: Bool {
        if case .new = self { true } else { false }
    }
}
