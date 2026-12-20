import ShiplineCore
import SwiftUI
import WidgetKit

struct BoardRow: Identifiable {
    let id: String
    let symbol: String
    let tint: Color
    let title: String
    let detail: String?
}

extension BoardRow {
    init(_ entry: DeliveryBoard.Entry<DeliveryBoard.TodayNote>) {
        let (symbol, tint): (String, Color) = switch entry.note {
        case .window, .onTheWay: ("truck.box.fill", .orange)
        case .retry: ("door.left.hand.closed", .red)
        case .delayed: ("exclamationmark.triangle.fill", .red)
        }
        self.init(id: entry.id, symbol: symbol, tint: tint, title: entry.title, detail: entry.note.shortText)
    }

    init(_ entry: DeliveryBoard.Entry<PickupInfo?>) {
        self.init(id: entry.id, symbol: "shippingbox.fill", tint: .teal, title: entry.title, detail: entry.note?.pin.map { "PIN \($0)" } ?? "pickup")
    }

    init(_ entry: DeliveryBoard.Entry<DeliveryBoard.LaterNote>) {
        self.init(id: entry.id, symbol: "shippingbox", tint: .secondary, title: entry.title, detail: entry.note.text)
    }
}

extension DeliveryBoard {
    func rows(limit: Int) -> [BoardRow] {
        Array((today.map(BoardRow.init) + pickup.map(BoardRow.init) + later.map(BoardRow.init)).prefix(limit))
    }

    var otherCounts: String? {
        let parts = [(pickup.count, "pickup"), (later.count, "later")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension DeliveryBoard.TodayNote {
    func detail(source: String) -> String {
        switch self {
        case .window(let text): text
        case .onTheWay: source
        case .retry: source.isEmpty ? "Retry" : "Retry · \(source)"
        case .delayed: source.isEmpty ? "Delayed" : "Delayed · \(source)"
        }
    }
}

private extension Font {
    static func count(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
}

private struct RowLine: View {
    let row: BoardRow
    var showsSymbol = true
    var stacked = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if showsSymbol {
                Image(systemName: row.symbol).foregroundStyle(row.tint)
            }
            if stacked {
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.title).lineLimit(2)
                    detail
                }
            } else {
                detail
                Text(row.title).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var detail: some View {
        if let text = row.detail {
            Text(text)
                .fontWeight(.semibold)
                .foregroundStyle(showsSymbol ? row.tint : .primary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct SmallBoard: View {
    let board: DeliveryBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(board.today.count, format: .number)
                    .font(.count(44))
                    .foregroundStyle(board.today.isEmpty ? Color.secondary : .orange)
                Text("arriving\ntoday")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 2) {
                let rows = board.rows(limit: 2)
                ForEach(rows) { RowLine(row: $0, stacked: rows.count == 1) }
            }
            .font(.caption)
            .padding(.top, 6)
            Spacer(minLength: 0)
            if !board.pickup.isEmpty || !board.later.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    if !board.pickup.isEmpty {
                        Label("\(board.pickup.count) pickup", systemImage: "shippingbox.fill")
                            .labelStyle(.titleAndIcon)
                            .fontWeight(.semibold)
                            .foregroundStyle(.teal)
                    }
                    if !board.later.isEmpty {
                        Text("\(board.later.count) later").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct BoardColumns: View {
    let board: DeliveryBoard

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BoardColumn(title: "Today", tint: .orange, count: board.today.count) {
                if board.today.isEmpty {
                    Text("Nothing today").foregroundStyle(.secondary)
                }
                ForEach(board.today.prefix(board.today.count > 2 ? 1 : 2)) { entry in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.title).fontWeight(.semibold).lineLimit(1)
                        Text(entry.note.detail(source: entry.sourceDisplayName)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.bottom, 3)
                }
                MoreLine(hidden: board.today.count > 2 ? board.today.count - 1 : 0)
            }
            if let first = board.pickup.first {
                Divider()
                BoardColumn(title: "Pickup", tint: .teal, count: board.pickup.count) {
                    Text(first.title).fontWeight(.semibold).lineLimit(1)
                    if let room = first.note {
                        Text(room.room).foregroundStyle(.secondary).lineLimit(1)
                        if let pin = room.pin {
                            Text("PIN \(pin)").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                    } else {
                        Text(first.sourceDisplayName).foregroundStyle(.secondary).lineLimit(1)
                    }
                    MoreLine(hidden: board.pickup.count - 1)
                }
            }
            Divider()
            BoardColumn(title: "Later", tint: .secondary, count: board.later.count) {
                if board.later.isEmpty {
                    Text("Nothing later").foregroundStyle(.secondary)
                }
                let shown = board.later.count > 4 ? 3 : 4
                ForEach(board.later.prefix(shown)) { entry in
                    HStack(spacing: 4) {
                        Text(entry.title).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(entry.note.text).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                }
                MoreLine(hidden: max(board.later.count - shown, 0))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct BoardColumn<Content: View>: View {
    let title: String
    let tint: Color
    let count: Int
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .textCase(.uppercase)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.bottom, 4)
            Text(count, format: .number)
                .font(.count(26))
                .foregroundStyle(count == 0 ? Color.secondary : .primary)
                .padding(.bottom, 4)
            content.font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MoreLine: View {
    let hidden: Int

    var body: some View {
        if hidden > 0 {
            Text("+\(hidden) more").foregroundStyle(.secondary)
        }
    }
}

struct LockScreenBoard: View {
    let board: DeliveryBoard

    var body: some View {
        HStack(spacing: 6) {
            VStack(spacing: 0) {
                Text(board.today.count, format: .number).font(.count(34)).widgetAccentable()
                Text("today").font(.caption2.weight(.semibold)).opacity(0.8)
            }
            .frame(width: 36)
            VStack(alignment: .leading, spacing: 1) {
                let rows = board.rows(limit: 2)
                ForEach(rows) { RowLine(row: $0, showsSymbol: false, stacked: rows.count == 1 && board.otherCounts == nil) }
                if let others = board.otherCounts {
                    Text(others).opacity(0.6).lineLimit(1)
                }
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NothingOnTheWay: View {
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryRectangular {
            Label("Nothing on the way", systemImage: "shippingbox")
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "shippingbox").font(.title2)
                Text("Nothing on the way").font(.caption.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
