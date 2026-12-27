import Foundation
import ShiplineCore

public struct ShipmentService: Sendable {
    public static let tokenInfoKey = "ShiplineAPIToken"

    private let api: ShiplineAPI?
    private let transport: HTTPTransport
    private let errors: NativeErrors?

    public init(bundle: Bundle = .main, transport: HTTPTransport = HTTPTransport()) {
        let token = (bundle.object(forInfoDictionaryKey: Self.tokenInfoKey) as? String) ?? ""
        self.init(token: token, transport: transport, errors: bundle == .main ? .shared : nil)
    }

    init(token: String, transport: HTTPTransport, errors: NativeErrors?) {
        api = token.isEmpty ? nil : ShiplineAPI(token: token)
        self.transport = transport
        self.errors = errors
    }

    private func decode<T: Decodable>(_ type: T.Type, from response: HTTPResponse) throws(ShiplineAPIError) -> T {
        do {
            return try ShiplineAPI.decode(type, from: response)
        } catch {
            if error == .undecodable { errors?.report(.responseDecode) }
            throw error
        }
    }

    public func shipments() async throws(ShiplineAPIError) -> ShipmentsResponse {
        guard let api else { throw .notConfigured }
        let response = try decode(ShipmentsResponse.self, from: await transport.send(api.listShipments()))
        if response.unreadable > 0 { errors?.report(.responseDecode) }
        return response
    }

    public func add(_ request: AddShipmentRequest) async throws(ShiplineAPIError) -> TrackedShipment {
        guard let api else { throw .notConfigured }
        return try decode(TrackedShipment.self, from: await transport.send(api.addShipment(request)))
    }

    public func report(shipmentID: String, _ update: DeviceUpdate) async throws(ShiplineAPIError) -> TrackedShipment {
        guard let api else { throw .notConfigured }
        return try decode(TrackedShipment.self, from: await transport.send(api.putEvents(shipmentID: shipmentID, update)))
    }

    public func deliveryPhoto(shipmentID: String) async throws(ShiplineAPIError) -> DeliveryPhoto {
        guard let api else { throw .notConfigured }
        return try decode(DeliveryPhoto.self, from: await transport.send(api.deliveryPhoto(shipmentID: shipmentID)))
    }

    public func setDestination(shipmentID: String, _ destination: String?) async throws(ShiplineAPIError) -> TrackedShipment {
        guard let api else { throw .notConfigured }
        return try decode(TrackedShipment.self, from: await transport.send(api.setDestination(shipmentID: shipmentID, destination)))
    }

    public func setArchived(shipmentID: String, _ archived: Bool) async throws(ShiplineAPIError) -> TrackedShipment {
        guard let api else { throw .notConfigured }
        return try decode(TrackedShipment.self, from: await transport.send(api.setArchived(shipmentID: shipmentID, archived)))
    }

    public func attachTracking(shipmentID: String, carrier: Carrier, trackingNumber: TrackingNumber) async throws(ShiplineAPIError) -> TrackedShipment {
        guard let api else { throw .notConfigured }
        return try decode(TrackedShipment.self, from: await transport.send(api.attachTracking(shipmentID: shipmentID, carrier: carrier, trackingNumber: trackingNumber)))
    }

    public func places() async throws(ShiplineAPIError) -> [Place] {
        guard let api else { throw .notConfigured }
        return try decode(PlaceList.self, from: await transport.send(api.listPlaces())).places
    }

    public func replacePlaces(_ places: [Place]) async throws(ShiplineAPIError) -> [Place] {
        guard let api else { throw .notConfigured }
        return try decode(PlaceList.self, from: await transport.send(api.replacePlaces(places))).places
    }

    public func uploadCapture(_ page: AmazonPage, html: String) async throws(ShiplineAPIError) {
        guard let api else { throw .notConfigured }
        try ShiplineAPI.check(await transport.send(api.uploadCapture(page, html: html)))
    }

    private func checkRegistration(_ response: HTTPResponse, code: NativeErrors.Code) throws(ShiplineAPIError) {
        switch response.status {
        case 401, 403, 408, 425, 429: break
        case 404 where code == .activityRegistration: break
        case 400..<500: errors?.report(code)
        default: break
        }
        try ShiplineAPI.check(response)
    }

    public func registerDevice(_ token: PushDeviceToken, platform: PushPlatform, environment: PushEnvironment, liveActivityStartToken: PushDeviceToken? = nil) async throws(ShiplineAPIError) {
        guard let api else { throw .notConfigured }
        let request = api.registerDevice(token, platform: platform, environment: environment, liveActivityStartToken: liveActivityStartToken)
        try checkRegistration(await transport.send(request), code: .pushRegistration)
    }

    public func registerLiveActivity(key: String, device: PushDeviceToken, pushToken: PushDeviceToken) async throws(ShiplineAPIError) {
        guard let api else { throw .notConfigured }
        let request = api.registerLiveActivity(key: key, device: device, pushToken: pushToken)
        try checkRegistration(await transport.send(request), code: .activityRegistration)
    }
}
