public enum Carrier: String, Codable, CaseIterable, Hashable, Sendable {
    case usps
    case ups
    case fedex
    case dhl
    case amazon
    case ontrac
    case lasership
    case gofo
    case appleStore = "apple_store"

    public var displayName: String {
        switch self {
        case .usps: "USPS"
        case .ups: "UPS"
        case .fedex: "FedEx"
        case .dhl: "DHL"
        case .amazon: "Amazon"
        case .ontrac: "OnTrac"
        case .lasership: "LaserShip"
        case .gofo: "GOFO"
        case .appleStore: "Apple Store"
        }
    }
}
