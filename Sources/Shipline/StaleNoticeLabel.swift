import ShiplineCore
import SwiftUI

struct StaleNoticeLabel: View {
    let notice: StaleNotice

    var body: some View {
        Label(notice.updated, systemImage: notice.reason.symbol)
            .labelStyle(.titleAndIcon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.orange)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(notice.reason.title), \(notice.updated)")
            .help(notice.reason.title)
    }
}

private extension StaleNotice.Reason {
    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .refreshFailed: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90"
        }
    }
}
