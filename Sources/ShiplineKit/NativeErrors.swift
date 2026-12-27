import Foundation
import ShiplineCore
import Synchronization

final class NativeErrors: Sendable {
    enum Code: String, Sendable {
        case cacheRead = "cache_read"
        case cacheDecode = "cache_decode"
        case cacheWrite = "cache_write"
        case responseDecode = "response_decode"
        case pushRegistration = "push_registration"
        case activityRegistration = "activity_registration"
    }

    static let shared: NativeErrors? = {
        let process = ProcessInfo.processInfo
        guard !DemoShipmentSource.isActive, !HTTPTransport.isForcedOffline,
              !process.arguments.contains("-snapshot"),
              process.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
              process.environment["XCTestConfigurationFilePath"] == nil,
              Bundle.main.bundleIdentifier == AppIdentity.bundleID,
              let token = Bundle.main.object(forInfoDictionaryKey: ShipmentService.tokenInfoKey) as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        return NativeErrors(token: token, build: build, configuration: .ephemeral)
    }()

    private let session: URLSession
    private let token: String
    private let build: String
    private let lastReport = Mutex<[Code: ContinuousClock.Instant]>([:])

    init?(token: String, build: String, configuration: URLSessionConfiguration) {
        guard !token.isEmpty, build.utf8.count <= 18, build.wholeMatch(of: /[0-9]+(?:\.[0-9]+){0,2}/) != nil else { return nil }
        self.token = token
        self.build = build
        configuration.timeoutIntervalForResource = 4
        configuration.timeoutIntervalForRequest = 4
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func report(_ code: Code) {
        guard !Task.isCancelled, lastReport.withLock({ times in
            let now = ContinuousClock.now
            if let last = times[code], now - last < .seconds(300) { return false }
            times[code] = now
            return true
        }) else { return }

        let body = ["code": code.rawValue, "platform": PushRegistration.platform.rawValue, "build": build]
        var request = URLRequest(url: ShiplineAPI.defaultBaseURL.appending(path: "v1/native-errors"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Shipline", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try? JSONEncoder().encode(body)
        session.dataTask(with: request) { _, _, _ in }.resume()
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
