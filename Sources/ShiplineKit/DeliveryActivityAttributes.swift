#if os(iOS)
import ActivityKit
import Foundation
import ShiplineCore

public struct DeliveryActivityAttributes: ActivityAttributes {
    public typealias ContentState = DeliveryDay

    public var key: String
    public var day: String
    public var place: String?

    public init(key: String, day: String, place: String?) {
        self.key = key
        self.day = day
        self.place = place
    }
}
#endif
