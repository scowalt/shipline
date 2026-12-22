import AppKit
import ShiplineKit
import SwiftUI

final class ShiplineMacAppDelegate: NSObject, NSApplicationDelegate {
    let store = ShipmentStore.launching(with: ProcessInfo.processInfo.arguments)

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let name = UserDefaults.standard.string(forKey: "snapshot") else {
            Task { await PushRegistration.start() }
            return
        }
        Task {
            let store = ShipmentStore()
            await store.refresh()
            let renderer = ImageRenderer(content: MenuBarDeliveries(store: store, scrolls: false).background(.background))
            renderer.scale = 2
            let url = URL.temporaryDirectory.appending(path: "\(name).png")
            if let image = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            NSApplication.shared.terminate(nil)
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await PushRegistration.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { _ = await store.refreshAfterPush() }
    }
}
