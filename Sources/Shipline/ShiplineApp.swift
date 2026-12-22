import ShiplineCore
import ShiplineKit
import SwiftUI
import UIKit

final class ShiplineAppDelegate: NSObject, UIApplicationDelegate {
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
}

@main
struct ShiplineApp: App {
    @UIApplicationDelegateAdaptor private var delegate: ShiplineAppDelegate
    @State private var store = ShipmentStore.launching(with: ProcessInfo.processInfo.arguments)

    var body: some Scene {
        WindowGroup {
            DeliveryListView(store: store)
                .onChange(of: store.shipments) { endFinishedActivities() }
                .onChange(of: store.state.asOf) { endFinishedActivities() }
        }
    }

    private func endFinishedActivities() {
        Task { await LiveActivities.shared.endFinished(store.shipments) }
    }
}
