import Foundation
import ShiplineCore
@testable import ShiplineKit
import Synchronization

nonisolated private final class Intercept: URLProtocol, @unchecked Sendable {
    struct Traffic {
        var status = 200
        var body = ""
        var error: URLError.Code?
        var reports: [URLRequest] = []
        var productRequests = 0
        var redirectReport = false
        var followedRedirect = false
    }

    static let traffic = Mutex(Traffic())

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Intercept.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private var capturedRequest: URLRequest {
        var captured = request
        guard let stream = request.httpBodyStream else { return captured }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 256)
        var data = Data()
        while stream.hasBytesAvailable {
            let n = stream.read(&bytes, maxLength: bytes.count)
            guard n > 0 else { break }
            data.append(contentsOf: bytes.prefix(n))
        }
        captured.httpBody = data
        return captured
    }

    override func startLoading() {
        let (status, body, failure) = Self.traffic.withLock { state -> (Int, String, URLError.Code?) in
            if request.url?.path == "/v1/native-errors" {
                state.reports.append(capturedRequest)
                return (state.redirectReport ? 307 : 503, "", nil)
            }
            if request.url?.host == "other.invalid" { state.followedRedirect = true }
            state.productRequests += 1
            return (state.status, state.body, state.error)
        }
        if let failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        if status == 307 {
            let destination = URL(string: "https://other.invalid/redirect")!
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct NativeErrorsTests {
    static var failures = 0

    static func check(_ passed: Bool, _ name: String) {
        if !passed { failures += 1 }
        print(passed ? "PASS" : "FAIL", name)
    }

    static func expectReports(_ expected: [String], _ label: String) async throws {
        try await Task.sleep(for: .milliseconds(200))
        let reports = Intercept.traffic.withLock { state in
            defer { state.reports.removeAll() }
            return state.reports
        }
        #if os(macOS)
        let platform = "macos"
        #else
        let platform = "ios"
        #endif
        var codes: [String] = []
        for request in reports {
            guard let data = request.httpBody, let body = try? JSONDecoder().decode([String: String].self, from: data) else {
                check(false, "Report must be a JSON object with string values")
                continue
            }
            let code = body["code"] ?? ""
            codes.append(code)
            check(request.url?.absoluteString == "https://shipline.scowalt.com/v1/native-errors" && request.httpMethod == "POST"
                  && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture"
                  && request.value(forHTTPHeaderField: "Content-Type") == "application/json"
                  && request.value(forHTTPHeaderField: "Cookie") == nil
                  && request.value(forHTTPHeaderField: "User-Agent") == "Shipline"
                  && request.value(forHTTPHeaderField: "Accept-Language") == "*"
                  && body == ["code": code, "platform": platform, "build": "123.4.5"], "Authenticated three-field \(platform) report")
        }
        check(codes.sorted() == expected.sorted(), "\(label) • expected \(expected), received \(codes)")
    }

    static func main() async throws {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("test.shipline.probe-") == true)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "shipments.json")
        let transport = HTTPTransport(session: URLSession(configuration: Intercept.configuration()))
        func reporter() -> NativeErrors {
            NativeErrors(token: "fixture", build: "123.4.5", configuration: Intercept.configuration())!
        }
        let errors = reporter()
        let cache = ShipmentCache(url: url, errors: errors)
        let service = ShipmentService(token: "fixture", transport: transport, errors: errors)
        func store() -> ShipmentStore { ShipmentStore(service: service, cache: cache, photos: nil) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = LastKnownShipments(fetchedAt: date, shipments: SampleShipments.all(now: date), unreadable: 1)
        check(NativeErrors.shared == nil && NativeErrors(token: "", build: "1", configuration: Intercept.configuration()) == nil
              && NativeErrors(token: "fixture", build: "1.user", configuration: Intercept.configuration()) == nil, "Missing configuration and invalid builds stay silent")
        check(store().state == .loading, "No saved list on first launch")
        try cache.save(sample)
        let initial = store()
        check(initial.state.asOf == sample.fetchedAt && initial.unreadable == 1 && initial.shipments == sample.shipments, "Saved list survives a cold launch")
        for status in [401, 403, 500] {
            Intercept.traffic.withLock { $0.status = status }
            await initial.refresh()
        }
        let device = Data(repeating: 1, count: 32)
        let token = PushDeviceToken(device)
        for status in [204, 401, 403, 408, 429, 500] {
            Intercept.traffic.withLock { $0.status = status }
            await PushRegistration.didRegister(deviceToken: device, service: service)
        }
        for failure in [URLError.Code.notConnectedToInternet, .cancelled, .timedOut] {
            Intercept.traffic.withLock { $0.error = failure }
            await initial.refresh()
            await PushRegistration.didRegister(deviceToken: device, service: service)
        }
        Intercept.traffic.withLock { $0.error = nil; $0.status = 404 }
        try? await service.registerLiveActivity(key: "ended", device: token, pushToken: token)
        try await expectReports([], "First use, valid cache, offline, cancellation, authorization, ended activity and server errors")

        try Data("{".utf8).write(to: url)
        check(store().state == .loading && cache.load() == nil && FileManager.default.fileExists(atPath: url.path), "Corrupt file remains, list still loads normally")
        try await expectReports(["cache_decode"], "Repeated corrupt cache, including rejected report")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let unwritable = store()
        Intercept.traffic.withLock { $0.status = 200; $0.body = #"{"shipments":[]}"# }
        await unwritable.refresh()
        check(unwritable.state.asOf != nil && unwritable.state.failure == nil, "Write failure does not fail refresh")
        try await expectReports(["cache_read", "cache_write"], "Unreadable and unwritable cache")

        Intercept.traffic.withLock { $0.body = "{" }
        await initial.refresh()
        check(initial.state == .known(asOf: sample.fetchedAt, failure: .undecodable) && initial.shipments == sample.shipments, "Malformed success keeps the previous list and error")
        _ = try? await service.places()
        try await expectReports(["response_decode"], "Malformed successes on multiple routes")
        let partial = ShipmentService(token: "fixture", transport: transport, errors: reporter())
        Intercept.traffic.withLock { $0.body = #"{"shipments":[{"id":"fixture"}]}"# }
        let response = try await partial.shipments()
        check(response.shipments.isEmpty && response.unreadable == 1, "Unreadable rows retain the count")
        try await expectReports(["response_decode"], "Partial shipment response")

        Intercept.traffic.withLock { $0.status = 400; $0.productRequests = 0 }
        await PushRegistration.didRegister(deviceToken: device, service: service)
        await PushRegistration.didReceive(liveActivityStartToken: device, service: service)
        var expected = ["push_registration"]
        #if os(iOS)
        try? await service.registerLiveActivity(key: "fixture", device: token, pushToken: token)
        expected.append("activity_registration")
        #endif
        try await expectReports(expected, "Permanent registration rejections")
        check(PushRegistration.deviceToken == token && Intercept.traffic.withLock { $0.productRequests } == expected.count + 1, "Token retained without product retries")
        Intercept.traffic.withLock { $0.redirectReport = true }
        try FileManager.default.removeItem(at: url)
        try Data(#"{"shipments":[{}],"fetchedAt":123,"unreadable":1}"#.utf8).write(to: url)
        let damaged = ShipmentCache(url: url, errors: reporter())
        check(damaged.load()?.unreadable == 2, "A damaged row adds to the previous unreadable count")
        try await expectReports(["cache_decode"], "Partial cache decode")
        check(!Intercept.traffic.withLock { $0.followedRedirect }, "Cross-origin redirect refused")
        if failures > 0 { exit(1) }
    }
}
