import SwiftUI

enum Capitalization {
    case words
    case characters
}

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
