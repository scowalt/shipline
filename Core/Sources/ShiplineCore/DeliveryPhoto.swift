import Foundation

public struct DeliveryPhoto: Codable, Hashable, Sendable {
    public static let maxBytes = 1_000_000

    public let contentType: String
    public let data: Data

    public init?(data: Data) {
        guard !data.isEmpty, data.count <= Self.maxBytes, let type = Self.contentType(of: data) else { return nil }
        contentType = type
        self.data = data
    }

    enum CodingKeys: String, CodingKey {
        case data
        case contentType = "content_type"
    }

    private static func contentType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.count == 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        return nil
    }
}
