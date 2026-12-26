import BackgroundTasks
import ShiplineCore
import ShiplineKit
import SwiftUI
import UIKit

final class ShiplineAppDelegate: NSObject, UIApplicationDelegate {
    let store = ShipmentStore.launching(with: ProcessInfo.processInfo.arguments)

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains(DemoShipmentSource.launchArgument) {
            let scenes = SampleDeliveryDays.scenes(in: arguments)
            Task { await LiveActivities.shared.startSamples(scenes.isEmpty ? [.three] : scenes) }
        } else {
            LiveActivities.shared.observe()
            Task { await PushRegistration.start() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task {
            await PushRegistration.didRegister(deviceToken: deviceToken)
            await LiveActivities.shared.deviceTokenChanged()
        }
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let outcome = await store.refreshAfterPush()
        if outcome == .failed { return .failed }
        await LiveActivities.shared.endFinished(store.shipments)
        return outcome == .changed ? .newData : .noData
    }

    func scheduleRefresh() {
        guard !DemoShipmentSource.isActive else { return }
        let request = BGAppRefreshTaskRequest(identifier: AppIdentity.refreshTaskID)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func refreshInBackground() async {
        scheduleRefresh()
        await store.refreshInBackground()
        guard !Task.isCancelled, store.state.failure == nil else { return }
        await LiveActivities.shared.endFinished(store.shipments)
    }
}

@main
struct ShiplineApp: App {
    @UIApplicationDelegateAdaptor private var delegate: ShiplineAppDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var store: ShipmentStore { delegate.store }

    var body: some Scene {
        WindowGroup {
            DeliveryListView(store: store)
                .onChange(of: store.shipments) { endFinishedActivities() }
                .onChange(of: store.state.asOf) { endFinishedActivities() }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { delegate.scheduleRefresh() }
        }
        .backgroundTask(.appRefresh(AppIdentity.refreshTaskID)) {
            await delegate.refreshInBackground()
        }
    }

    private func endFinishedActivities() {
        Task { await LiveActivities.shared.endFinished(store.shipments) }
    }
}
