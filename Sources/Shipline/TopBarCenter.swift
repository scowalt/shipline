#if os(iOS)
import ShiplineCore
import SwiftUI

struct TopBarCenter: View {
    static let largeTitleHeight: CGFloat = 40

    let notice: StaleNotice?
    let title: String
    let titleScrolledAway: Bool

    var body: some View {
        if let notice {
            StaleNoticeLabel(notice: notice)
        } else {
            Text(title)
                .font(.headline)
                .opacity(titleScrolledAway ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: titleScrolledAway)
                .accessibilityHidden(!titleScrolledAway)
        }
    }
}
#endif
