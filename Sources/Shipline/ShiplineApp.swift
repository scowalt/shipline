import ShiplineKit
import SwiftUI
import UIKit

final class ShiplineAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !ProcessInfo.processInfo.arguments.contains(DemoShipmentSource.launchArgument) {
            Task { await PushRegistration.start() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await PushRegistration.didRegister(deviceToken: deviceToken) }
    }
}

@main
struct ShiplineApp: App {
    @UIApplicationDelegateAdaptor private var delegate: ShiplineAppDelegate
    @State private var store = ShipmentStore.launching(with: ProcessInfo.processInfo.arguments)

    var body: some Scene {
        WindowGroup {
            DeliveryListView(store: store)
        }
    }
}
