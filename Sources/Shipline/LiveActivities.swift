#if os(iOS)
import ActivityKit
import Foundation
import ShiplineCore
import ShiplineKit

final class LiveActivities {
    static let shared = LiveActivities()

    private let service = ShipmentService()
    private var watched: Set<String> = []
    private var pushTokens: [String: PushDeviceToken] = [:]
    private var observing = false

    func observe() {
        guard !observing else { return }
        observing = true
        Task {
            for await token in Activity<DeliveryActivityAttributes>.pushToStartTokenUpdates {
                await PushRegistration.didReceive(liveActivityStartToken: token)
            }
        }
        Task {
            for await activity in Activity<DeliveryActivityAttributes>.activityUpdates {
                watch(activity)
            }
        }
        Activity<DeliveryActivityAttributes>.activities.forEach(watch)
    }

    func deviceTokenChanged() async {
        for key in pushTokens.keys {
            await report(key)
        }
    }

    func endFinished(_ shipments: [TrackedShipment]) async {
        let now = Date.now
        for activity in Activity<DeliveryActivityAttributes>.activities where activity.activityState == .active {
            guard let final = activity.content.state.finished(by: shipments) else { continue }
            await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .after(now.addingTimeInterval(DeliveryDay.lingerWhenDone)))
        }
    }

    func startSamples(_ scenes: [SampleDeliveryDays.Scene]) async {
        for activity in Activity<DeliveryActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let now = Date.now
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        for scene in scenes {
            _ = try? Activity.request(
                attributes: DeliveryActivityAttributes(key: "demo-\(scene.rawValue)", day: day, place: scene.place),
                content: ActivityContent(state: SampleDeliveryDays.day(scene, now: now), staleDate: nil),
                pushType: nil
            )
        }
    }

    private func watch(_ activity: Activity<DeliveryActivityAttributes>) {
        guard watched.insert(activity.id).inserted else { return }
        let key = activity.attributes.key
        Task {
            for await token in activity.pushTokenUpdates {
                pushTokens[key] = PushDeviceToken(token)
                await report(key)
            }
        }
    }

    private func report(_ key: String) async {
        guard let device = PushRegistration.deviceToken, let token = pushTokens[key] else { return }
        try? await service.registerLiveActivity(key: key, device: device, pushToken: token)
    }
}
#endif
