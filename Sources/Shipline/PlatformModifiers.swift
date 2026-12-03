import SwiftUI
#if os(macOS)
import AppKit
#endif

enum Capitalization {
    case words
    case characters
}

#if !os(macOS)
private struct ForegroundActivationModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase) { _, phase in
            if phase == .active { action() }
        }
    }
}
#endif

extension View {
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    func capitalization(_ capitalization: Capitalization) -> some View {
        #if os(iOS)
        textInputAutocapitalization(capitalization == .words ? .words : .characters)
        #else
        self
        #endif
    }

    func onAppBecomeActive(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in action() }
        #else
        modifier(ForegroundActivationModifier(action: action))
        #endif
    }
}

extension ToolbarItemPlacement {
    static var leadingBar: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}
