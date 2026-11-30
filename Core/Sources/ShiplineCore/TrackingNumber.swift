public struct TrackingNumber: Codable, Hashable, Sendable, CustomStringConvertible {
    public let value: String

    public init?(_ raw: String) {
        let normalized = String(raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        guard (6...40).contains(normalized.count) else { return nil }
        value = normalized
    }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let number = TrackingNumber(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a tracking number: \(raw)"))
        }
        self = number
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var description: String { value }
}
