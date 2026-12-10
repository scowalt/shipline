import Foundation

public enum SampleDeliveryDays {
    public static let launchArgument = "-live-activity"

    public enum Scene: String, CaseIterable, Sendable {
        case one
        case two
        case three
        case landing
        case landed
        case late

        public var place: String {
            switch self {
            case .one: "Parents"
            case .two, .three, .landing, .landed, .late: "SoMA"
            }
        }
    }

    public static func scenes(in arguments: [String]) -> [Scene] {
        guard let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) else { return [] }
        return arguments[index + 1].split(separator: ",").compactMap { Scene(rawValue: String($0)) }
    }

    public static func day(_ scene: Scene, now: Date, calendar: Calendar = .current) -> DeliveryDay {
        let hour = 3_600
        let seconds = Int(now.timeIntervalSince1970)
        let nextHour = Int((calendar.dateInterval(of: .hour, for: now)?.end ?? now).timeIntervalSince1970)
        let thisHour = Int((calendar.dateInterval(of: .hour, for: now)?.start ?? now).timeIntervalSince1970)
        let truckLeft = thisHour - 3 * hour + 11 * 60
        func package(_ id: String, _ title: String, _ carrier: Carrier, _ phase: DeliveryLiveState.Phase, due: DeliveryLiveState.Due? = nil, depot: String? = "New York, NY", outSince: Int? = nil) -> DeliveryLiveState {
            DeliveryLiveState(id: "demo_live_\(id)", title: title, carrier: carrier, phase: phase, outSince: outSince ?? truckLeft, due: due, depot: depot)
        }
        let henley = { (phase: DeliveryLiveState.Phase) in package("henley", "Thermal henley", .usps, phase, due: .window(start: nextHour, end: nextHour + 4 * hour)) }
        let thermometer = { (phase: DeliveryLiveState.Phase) in package("thermometer", "Folding probe thermometer", .usps, phase, due: .by(deadline: nextHour + 5 * hour + 1_800)) }
        let toothpaste = { (phase: DeliveryLiveState.Phase) in package("toothpaste", "Hydroxyapatite toothpaste, 3 pack", .usps, phase, due: .by(deadline: nextHour + 5 * hour + 1_800)) }
        let riceCooker = package("rice_cooker", "Rice cooker", .fedex, .out, depot: "Brooklyn, NY", outSince: truckLeft - 57 * 60)
        let deliveredAt = seconds - 10 * 60
        switch scene {
        case .one:
            return DeliveryDay([riceCooker])
        case .two:
            return DeliveryDay([henley(.out), riceCooker])
        case .three:
            return DeliveryDay([henley(.out), thermometer(.out), toothpaste(.out)])
        case .landing:
            return DeliveryDay([thermometer(.out), toothpaste(.out), henley(.delivered(at: deliveredAt))])
        case .landed:
            return DeliveryDay([henley(.delivered(at: deliveredAt)), thermometer(.delivered(at: deliveredAt)), toothpaste(.delivered(at: deliveredAt))])
        case .late:
            return DeliveryDay([
                package("henley", "Thermal henley", .usps, .late, due: .window(start: thisHour - 4 * hour, end: thisHour)),
                package("thermometer", "Folding probe thermometer", .usps, .late, due: .by(deadline: thisHour - 40 * 60)),
                riceCooker,
            ])
        }
    }
}
