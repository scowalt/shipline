import Foundation
import ShiplineCore
import UserNotifications

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum PushRegistration {
    public static let environmentInfoKey = "ShiplineAPNSEnvironment"

    static var platform: PushPlatform {
        #if os(macOS)
        .macos
        #else
        .ios
        #endif
    }

    static func environment(bundle: Bundle = .main) -> PushEnvironment {
        (bundle.object(forInfoDictionaryKey: environmentInfoKey) as? String).flatMap(PushEnvironment.init(rawValue:)) ?? .sandbox
    }

    @MainActor
    public static func start() async {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }
        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif canImport(AppKit)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    public static func didRegister(deviceToken: Data, service: ShipmentService = ShipmentService()) async {
        try? await service.registerDevice(PushDeviceToken(deviceToken), platform: platform, environment: environment())
    }
}
