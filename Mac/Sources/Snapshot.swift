import AppKit
import SwiftUI

final class SnapshotDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let name = UserDefaults.standard.string(forKey: "snapshot") else { return }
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
}
