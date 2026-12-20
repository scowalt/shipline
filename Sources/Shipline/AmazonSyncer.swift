import Foundation
import Observation
import ShiplineCore
import ShiplineKit
import WebKit

@Observable
final class AmazonSyncer {
    static let shared = AmazonSyncer()

    struct Outcome: Hashable {
        var at: Date
        var lines: [String]
        var failure: String?
        var unmatched: [PostalAddress] = []
    }

    enum State: Hashable {
        case idle
        case syncing(page: Int, of: Int)
    }

    private static let lastSyncKey = "AmazonLastSync"
    private static let automaticGap: TimeInterval = 10 * 60
    private static let pause: Duration = .milliseconds(1500)

    private(set) var state: State = .idle
    private(set) var outcome: Outcome?
    private(set) var lastSynced: Date? = UserDefaults.standard.object(forKey: lastSyncKey) as? Date
    private var webView: WKWebView?
    private let navigation = NavigationWaiter()
    private let service: ShipmentService

    init(service: ShipmentService = ShipmentService()) {
        self.service = service
    }

    var isSyncing: Bool { state != .idle }

    func syncIfDue() async {
        guard let lastSynced, Date.now.timeIntervalSince(lastSynced) >= Self.automaticGap else { return }
        await sync()
    }

    func syncIfEnabled() async {
        guard lastSynced != nil else { return }
        await sync()
    }

    func sync() async {
        guard !isSyncing else { return }
        state = .syncing(page: 1, of: 1)
        defer {
            state = .idle
            webView = nil
        }
        var lines: [String] = []
        var unmatched: [PostalAddress] = []
        let places = PlacesModel.shared.places
        do {
            let existing = try await service.shipments().shipments
            let history = try await load(AmazonPage.orderHistory.url)
            let deliveries = AmazonSync.due(AmazonOrders.deliveries(inOrderHistory: history), existing: existing)
            if deliveries.isEmpty { lines.append("No active Amazon deliveries.") }
            for (index, delivery) in deliveries.enumerated() {
                state = .syncing(page: index + 2, of: deliveries.count + 1)
                try await Task.sleep(for: Self.pause)
                let name = AmazonOrders.label(for: delivery.titles) ?? delivery.headline
                do {
                    let page = try await load(delivery.trackURL)
                    let package = AmazonOrders.package(inTrackPage: page)
                    let shipTo = try await shipTo(onTrackPage: page, delivery: delivery)
                    let place = shipTo.flatMap { PlaceMatcher.place(for: $0, in: places) }
                    if let shipTo, place == nil, !unmatched.contains(shipTo) { unmatched.append(shipTo) }
                    let photo = await download(AmazonSync.photoToFetch(for: package, existing: existing))
                    let result = try await apply(AmazonSync.step(for: package, delivery: delivery, existing: existing, destination: place?.name, photo: photo))
                    lines.append("\(name): \(result)\(place.map { " · \($0.name)" } ?? "")")
                } catch let error as SyncError {
                    if case .signedOut = error { throw error }
                    lines.append("\(name): \(describe(error))")
                } catch {
                    lines.append("\(name): \(describe(error))")
                }
            }
            finish(Outcome(at: .now, lines: lines, unmatched: unmatched))
        } catch {
            finish(Outcome(at: .now, lines: lines, failure: describe(error), unmatched: unmatched))
        }
    }

    func signOut() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let amazon = records.filter { $0.displayName.localizedCaseInsensitiveContains("amazon") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: amazon)
        UserDefaults.standard.removeObject(forKey: Self.lastSyncKey)
        lastSynced = nil
        outcome = nil
    }

    private func finish(_ result: Outcome) {
        outcome = result
        if result.failure == nil {
            lastSynced = result.at
            UserDefaults.standard.set(result.at, forKey: Self.lastSyncKey)
        }
    }

    private func apply(_ step: AmazonSyncStep) async throws -> String {
        switch step {
        case .notShippedYet:
            return "not shipped yet"
        case .unsupported(let carrier):
            return "\(carrier.displayName) isn't supported"
        case .alreadyTracked:
            return "already tracked"
        case .placeKnown(let id, let update):
            _ = try await service.report(shipmentID: id, update)
            return "already tracked"
        case .add(let request):
            _ = try await service.add(request)
            if case .carrier(let carrier, let trackingNumber) = request.tracking {
                return "added \(carrier.displayName) \(trackingNumber)"
            }
            return "added pending order"
        case .report(let id, let request, let update):
            let shipmentID: String
            if let id {
                shipmentID = id
            } else {
                shipmentID = try await service.add(request).id
            }
            _ = try await service.report(shipmentID: shipmentID, update)
            let updates = "\(update.events.count) update\(update.events.count == 1 ? "" : "s") from Amazon"
            return update.deliveryPhoto == nil ? updates : updates + " and the delivery photo"
        }
    }

    private func download(_ url: URL?) async -> DeliveryPhoto? {
        guard let url, let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return DeliveryPhoto(data: data)
    }

    private func shipTo(onTrackPage page: String, delivery: AmazonDelivery) async throws -> PostalAddress? {
        if let found = AmazonOrders.shipTo(inPage: page) { return found }
        guard let orderID = delivery.orderID,
              let url = URL(string: "https://www.amazon.com/gp/your-account/order-details?orderID=\(orderID)") else { return nil }
        try await Task.sleep(for: Self.pause)
        return AmazonOrders.shipTo(inPage: try await load(url))
    }

    private enum SyncError: Error {
        case signedOut
        case unreadable
    }

    private func load(_ url: URL) async throws -> String {
        let view = webView ?? makeWebView()
        try await navigation.wait { view.load(URLRequest(url: url)) }
        try await Task.sleep(for: .seconds(1))
        if let current = view.url, AmazonPage.isSignIn(current) { throw SyncError.signedOut }
        guard let html = try await view.evaluateJavaScript("document.documentElement.outerHTML") as? String else { throw SyncError.unreadable }
        return html
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        view.navigationDelegate = navigation
        webView = view
        return view
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case SyncError.signedOut: "Sign in to Amazon first."
        case SyncError.unreadable: "Amazon sent a page Shipline couldn't read."
        case let error as ShiplineAPIError: error.message
        default: error.localizedDescription
        }
    }
}
