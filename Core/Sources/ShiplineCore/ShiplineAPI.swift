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
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

public enum PushPlatform: String, Sendable {
    case ios
    case macos
}

public enum PushEnvironment: String, Sendable {
    case sandbox
    case production
}

public struct PushDeviceToken: Hashable, Sendable {
    public let hex: String

    public init(_ data: Data) {
        hex = data.map { String(format: "%02x", $0) }.joined()
    }

    public init?(hex: String) {
        guard !hex.isEmpty, hex.count.isMultiple(of: 2), hex.allSatisfy(\.isHexDigit) else { return nil }
        self.hex = hex.lowercased()
    }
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
    public var tracking: ShipmentTracking
    public var label: String?
    public var merchant: String?
    public var destination: String?
    public var orderID: String?
    public var estimate: DeliveryEstimate?
    public var orderURL: URL?
    public var orderedAt: Date?
    public var items: [String]
    public var itemImages: [String: URL]
    public var timeZone: TimeZone

    public var carrier: Carrier? { tracking.carrier }
    public var trackingNumber: TrackingNumber? { tracking.trackingNumber }

    public init(carrier: Carrier, trackingNumber: TrackingNumber, label: String? = nil, destination: String? = nil, orderID: String? = nil, items: [String] = [], itemImages: [String: URL] = [:], merchant: String? = nil, orderURL: URL? = nil) {
        tracking = .carrier(carrier, trackingNumber)
        self.label = Self.trimmed(label)
        self.merchant = Self.trimmed(merchant)
        self.destination = Self.trimmed(destination)
        self.orderID = Self.trimmed(orderID)
        estimate = nil
        self.orderURL = orderURL
        orderedAt = nil
        self.items = items
        self.itemImages = itemImages
        timeZone = .current
    }

    public init(label: String? = nil, merchant: String? = nil, orderID: String? = nil, destination: String? = nil, estimate: DeliveryEstimate? = nil, orderURL: URL? = nil, orderedAt: Date? = nil, items: [String] = [], itemImages: [String: URL] = [:], timeZone: TimeZone = .current) {
        tracking = .notYetShipped
        self.label = Self.trimmed(label)
        self.merchant = Self.trimmed(merchant)
        self.destination = Self.trimmed(destination)
        self.orderID = Self.trimmed(orderID)
        self.estimate = estimate
        self.orderURL = orderURL
        self.orderedAt = orderedAt
        self.items = items
        self.itemImages = itemImages
        self.timeZone = timeZone
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    enum CodingKeys: String, CodingKey {
        case carrier, label, merchant, destination, items
        case itemImages = "item_images"
        case trackingNumber = "tracking_number"
        case orderID = "order_id"
        case estimatedDelivery = "estimated_delivery"
        case orderURL = "order_url"
        case orderedAt = "ordered_at"
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if case .carrier(let carrier, let trackingNumber) = tracking {
            try container.encode(carrier, forKey: .carrier)
            try container.encode(trackingNumber, forKey: .trackingNumber)
        }
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(merchant, forKey: .merchant)
        try container.encodeIfPresent(destination, forKey: .destination)
        try container.encodeIfPresent(orderID, forKey: .orderID)
        if let estimate {
            let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
            try container.encode(estimate.day.formatted(day), forKey: .estimatedDelivery)
        }
        if let orderURL, orderURL.scheme?.lowercased() == "https", orderURL.host()?.isEmpty == false {
            try container.encode(orderURL.absoluteString, forKey: .orderURL)
        }
        if let orderedAt {
            let stamp = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
            try container.encode(orderedAt.formatted(stamp), forKey: .orderedAt)
        }
        if !items.isEmpty { try container.encode(items, forKey: .items) }
        if !itemImages.isEmpty { try container.encode(itemImages.mapValues(\.absoluteString), forKey: .itemImages) }
    }
}

public struct DeviceUpdate: Encodable, Hashable, Sendable {
    public var status: DeliveryStatus
    public var label: String?
    public var estimate: DeliveryEstimate?
    public var events: [TrackingEvent]
    public var destination: String?
    public var orderID: String?
    public var items: [String]
    public var itemImages: [String: URL]
    public var deliveryPhoto: DeliveryPhoto?
    public var timeZone: TimeZone

    public init(status: DeliveryStatus, label: String? = nil, estimate: DeliveryEstimate?, events: [TrackingEvent], destination: String? = nil, orderID: String? = nil, items: [String] = [], itemImages: [String: URL] = [:], deliveryPhoto: DeliveryPhoto? = nil, timeZone: TimeZone = .current) {
        self.status = status
        self.label = label
        self.estimate = estimate
        self.events = events
        self.destination = destination
        self.orderID = orderID
        self.items = items
        self.itemImages = itemImages
        self.deliveryPhoto = deliveryPhoto
        self.timeZone = timeZone
    }

    public static func statusName(_ status: DeliveryStatus) -> String? {
        switch status {
        case .ordered: "Ordered"
        case .awaitingCarrier: nil
        case .preTransit: "PreTransit"
        case .inTransit: "InTransit"
        case .outForDelivery: "OutForDelivery"
        case .readyForPickup: "ReadyForPickup"
        case .delivered: "Delivered"
        case .attemptFailed: "AttemptFailed"
        case .exception: "Exception"
        case .returnedToSender: "ReturnedToSender"
        }
    }

    private struct WireEvent: Encodable {
        var occurred_at: String
        var status: String
        var summary: String
        var location: String?
    }

    private struct WireWindow: Encodable {
        var start: String
        var end: String
    }

    private struct Wire: Encodable {
        var source = "device"
        var status: String?
        var label: String?
        var estimated_delivery: String?
        var estimated_window: WireWindow?
        var destination: String?
        var order_id: String?
        var items: [String]?
        var item_images: [String: String]?
        var delivery_photo: DeliveryPhoto?
        var events: [WireEvent]
    }

    public func encode(to encoder: any Encoder) throws {
        let stamp = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        let wire = Wire(
            status: Self.statusName(status),
            label: label,
            estimated_delivery: estimate.map { $0.day.formatted(day) },
            estimated_window: estimate.flatMap { estimate in
                guard case .window(let interval) = estimate else { return nil }
                return WireWindow(start: interval.start.formatted(stamp), end: interval.end.formatted(stamp))
            },
            destination: destination,
            order_id: orderID,
            items: items.isEmpty ? nil : items,
            item_images: itemImages.isEmpty ? nil : itemImages.mapValues(\.absoluteString),
            delivery_photo: deliveryPhoto,
            events: events.compactMap { event in
                Self.statusName(event.status).map { WireEvent(occurred_at: event.occurredAt.formatted(stamp), status: $0, summary: event.summary, location: event.location) }
            }
        )
        try wire.encode(to: encoder)
    }
}

public struct ShiplineAPI: Sendable {
    public static let defaultBaseURL = URL(string: "https://shipline.scowalt.com")!
    public static let trackedCarriers: [Carrier] = [.ups, .fedex, .usps, .ontrac, .lasership, .gofo]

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
        switch body.tracking {
        case .carrier(let carrier, _):
            guard Self.trackedCarriers.contains(carrier) || carrier == .amazon else {
                throw .invalidRequest("Shipline can't track \(carrier.displayName) yet.")
            }
        case .notYetShipped:
            guard body.label != nil || body.merchant != nil || body.orderID != nil || !body.items.isEmpty else {
                throw .invalidRequest("Add a label, store, or order number.")
            }
        }
        var built = request(.post, "v1/shipments")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONEncoder().encode(body)
        return built
    }

    public func attachTracking(shipmentID: String, carrier: Carrier, trackingNumber: TrackingNumber) throws(ShiplineAPIError) -> HTTPRequest {
        guard Self.trackedCarriers.contains(carrier) || carrier == .amazon else {
            throw .invalidRequest("Shipline can't track \(carrier.displayName) yet.")
        }
        var built = request(.patch, "v1/shipments/\(shipmentID)")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONSerialization.data(
            withJSONObject: ["carrier": carrier.rawValue, "tracking_number": trackingNumber.value],
            options: .sortedKeys
        )
        return built
    }

    public func putEvents(shipmentID: String, _ update: DeviceUpdate) -> HTTPRequest {
        var built = request(.put, "v1/shipments/\(shipmentID)/events")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONEncoder().encode(update)
        return built
    }

    public func deliveryPhoto(shipmentID: String) -> HTTPRequest {
        request(.get, "v1/shipments/\(shipmentID)/photo")
    }

    public func setDestination(shipmentID: String, _ destination: String?) -> HTTPRequest {
        var built = request(.patch, "v1/shipments/\(shipmentID)")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONSerialization.data(withJSONObject: ["destination": destination.map { $0 as Any } ?? NSNull()])
        return built
    }

    public func setArchived(shipmentID: String, _ archived: Bool) -> HTTPRequest {
        var built = request(.patch, "v1/shipments/\(shipmentID)")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONSerialization.data(withJSONObject: ["archived": archived])
        return built
    }

    public func listPlaces() -> HTTPRequest {
        request(.get, "v1/places")
    }

    public func replacePlaces(_ places: [Place]) -> HTTPRequest {
        var built = request(.put, "v1/places")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONEncoder().encode(PlaceList(places: places))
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

    public func registerDevice(_ token: PushDeviceToken, platform: PushPlatform, environment: PushEnvironment, liveActivityStartToken: PushDeviceToken? = nil) -> HTTPRequest {
        var built = request(.put, "v1/devices/\(token.hex)")
        built.headers["Content-Type"] = "application/json"
        var body = ["platform": platform.rawValue, "environment": environment.rawValue]
        body["live_activity_start_token"] = liveActivityStartToken?.hex
        built.body = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return built
    }

    public func registerLiveActivity(key: String, device: PushDeviceToken, pushToken: PushDeviceToken) -> HTTPRequest {
        var built = request(.put, "v1/live-activities/\(key)/devices/\(device.hex)")
        built.headers["Content-Type"] = "application/json"
        built.body = try? JSONSerialization.data(withJSONObject: ["push_token": pushToken.hex], options: .sortedKeys)
        return built
    }

    public func unregisterDevice(_ token: PushDeviceToken) -> HTTPRequest {
        request(.delete, "v1/devices/\(token.hex)")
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
