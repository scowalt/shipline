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
    static let deviceTokenKey = "ShiplinePushDeviceToken"
    static let liveActivityStartTokenKey = "ShiplineLiveActivityStartToken"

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

    public static var deviceToken: PushDeviceToken? {
        UserDefaults.standard.string(forKey: deviceTokenKey).flatMap(PushDeviceToken.init(hex:))
    }

    static var liveActivityStartToken: PushDeviceToken? {
        UserDefaults.standard.string(forKey: liveActivityStartTokenKey).flatMap(PushDeviceToken.init(hex:))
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
        UserDefaults.standard.set(PushDeviceToken(deviceToken).hex, forKey: deviceTokenKey)
        await register(service: service)
    }

    public static func didReceive(liveActivityStartToken: Data, service: ShipmentService = ShipmentService()) async {
        UserDefaults.standard.set(PushDeviceToken(liveActivityStartToken).hex, forKey: liveActivityStartTokenKey)
        await register(service: service)
    }

    static func register(service: ShipmentService) async {
        guard let deviceToken else { return }
        try? await service.registerDevice(deviceToken, platform: platform, environment: environment(), liveActivityStartToken: liveActivityStartToken)
    }
}
