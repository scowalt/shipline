import Foundation
import ShiplineCore

public struct HTTPTransport: Sendable {
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .networkConnectionLost,
        .timedOut,
        .cannotFindHost,
        .cannotConnectToHost,
        .dnsLookupFailed,
        .dataNotAllowed,
        .internationalRoamingOff,
    ]

    public static let offlineArgument = "-offline"

    public static var isForcedOffline: Bool { ProcessInfo.processInfo.arguments.contains(offlineArgument) }

    private let userAgent: String
    private let session: URLSession

    public init(bundle: Bundle = .main) {
        self.init(bundle: bundle, session: Self.sharedSession)
    }

    init(bundle: Bundle = .main, session: URLSession) {
        self.session = session
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        userAgent = version.map { "Shipline/\($0)" } ?? "Shipline"
    }

    public func send(_ request: HTTPRequest) async throws(ShiplineAPIError) -> HTTPResponse {
        if Self.isForcedOffline { throw .offline }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return HTTPResponse(status: response.statusCode, body: data)
        } catch let error as URLError where Self.offlineCodes.contains(error.code) {
            throw .offline
        } catch {
            throw .transport(error.localizedDescription)
        }
    }
}
