import Foundation

public enum ShiplineAPIError: Error, Hashable, Sendable {
    case notConfigured
    case unauthorized
    case invalidRequest(String)
    case server(status: Int)
    case offline
    case undecodable
    case transport(String)

    public var message: String {
        switch self {
        case .notConfigured: "This build has no Shipline API token."
        case .unauthorized: "The Shipline server rejected the API token."
        case .invalidRequest(let message): message
        case .server(let status): "The Shipline server returned an error (\(status))."
        case .offline: "You're offline."
        case .undecodable: "The Shipline server sent a response Shipline couldn't read."
        case .transport(let message): message
        }
    }
}

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
}

public struct HTTPRequest: Hashable, Sendable {
    public var method: HTTPMethod
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
}

public struct HTTPResponse: Hashable, Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public struct AddShipmentRequest: Encodable, Hashable, Sendable {
    public var carrier: Carrier
    public var trackingNumber: TrackingNumber
    public var label: String?

    public init(carrier: Carrier, trackingNumber: TrackingNumber, label: String? = nil) {
        self.carrier = carrier
        self.trackingNumber = trackingNumber
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = trimmed?.isEmpty == false ? trimmed : nil
    }

    enum CodingKeys: String, CodingKey {
        case carrier, label
        case trackingNumber = "tracking_number"
    }
}

public struct ShiplineAPI: Sendable {
    public static let defaultBaseURL = URL(string: "https://shipline.scowalt.com")!
    public static let trackedCarriers: [Carrier] = [.ups, .fedex, .usps]

    public let baseURL: URL
    public let token: String

    public init(baseURL: URL = defaultBaseURL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    public func listShipments() -> HTTPRequest {
        request(.get, "v1/shipments")
    }

    public func addShipment(_ body: AddShipmentRequest) throws(ShiplineAPIError) -> HTTPRequest {
        guard Self.trackedCarriers.contains(body.carrier) else {
            throw .invalidRequest("Shipline can't track \(body.carrier.displayName) yet.")
        }
        var built = request(.post, "v1/shipments")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONEncoder().encode(body)
        return built
    }

    public func uploadCapture(_ page: AmazonPage, html: String) -> HTTPRequest {
        var built = request(.post, "v1/captures")
        var components = URLComponents(url: built.url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "kind", value: page.kind.rawValue), URLQueryItem(name: "url", value: page.url.absoluteString)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        built.url = components.url!
        built.headers["Content-Type"] = "text/html; charset=utf-8"
        built.body = Data(html.utf8)
        return built
    }

    private func request(_ method: HTTPMethod, _ path: String) -> HTTPRequest {
        HTTPRequest(method: method, url: baseURL.appending(path: path), headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"])
    }

    public static func check(_ response: HTTPResponse) throws(ShiplineAPIError) {
        switch response.status {
        case 200..<300: return
        case 401, 403: throw .unauthorized
        case 400..<500: throw .invalidRequest(errorMessage(response.body) ?? "The Shipline server refused the request (\(response.status)).")
        default: throw .server(status: response.status)
        }
    }

    public static func decode<T: Decodable>(_ type: T.Type, from response: HTTPResponse) throws(ShiplineAPIError) -> T {
        try check(response)
        do {
            return try JSONDecoder().decode(T.self, from: response.body)
        } catch {
            throw .undecodable
        }
    }

    private static func errorMessage(_ body: Data) -> String? {
        let reply = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return (reply?["error"] as? [String: Any])?["message"] as? String
    }
}
