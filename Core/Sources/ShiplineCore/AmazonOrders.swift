import Foundation

public struct AmazonDelivery: Hashable, Sendable {
    public var orderID: String?
    public var headline: String
    public var titles: [String]
    public var trackURL: URL
    public var images: [String: URL]

    public init(orderID: String?, headline: String, titles: [String], trackURL: URL, images: [String: URL] = [:]) {
        self.orderID = orderID
        self.headline = headline
        self.titles = titles
        self.trackURL = trackURL
        self.images = images
    }

    public var stage: AmazonDeliveryStage {
        let text = headline.lowercased()
        if text.hasPrefix("delivered today") || text.hasPrefix("delivered yesterday") { return .justDelivered }
        if text.hasPrefix("delivered") || text.contains("cancel") || text.contains("return") { return .settled }
        return .underway
    }

    public var packageKey: String {
        let query = URLComponents(url: trackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in query.first { $0.name.lowercased() == name }?.value }
        guard let order = value("orderid"), let shipment = value("shipmentid") else { return trackURL.absoluteString }
        return order + "/" + shipment
    }
}

public enum AmazonDeliveryStage: Hashable, Sendable {
    case underway
    case justDelivered
    case settled
}

public enum AmazonMilestone: String, Hashable, Sendable {
    case ordered = "ORDERED"
    case shipped = "SHIPPED"
    case outForDelivery = "OUT_FOR_DELIVERY"
    case delivered = "DELIVERED"
}

public struct AmazonPackage: Hashable, Sendable {
    public var headline: String?
    public var milestone: AmazonMilestone?
    public var carrierName: String?
    public var trackingNumber: TrackingNumber?
    public var events: [TrackingEvent]
    public var titles: [String]
    public var titlesAreListed = false
    public var images: [String: URL]
    public var estimate: DeliveryEstimate?
    public var deliveryPhoto: URL?

    public var carrier: Carrier? {
        let name = carrierName?.lowercased() ?? ""
        if name.contains("amazon") { return .amazon }
        if name.contains("usps") || name.contains("postal") { return .usps }
        if name.contains("ups") { return .ups }
        if name.contains("fedex") { return .fedex }
        return trackingNumber.flatMap(CarrierDetector.detect)
    }

    public var status: DeliveryStatus {
        if let newest = events.max(by: { $0.occurredAt < $1.occurredAt }) { return newest.status }
        if headline?.lowercased().hasPrefix("delivered") == true { return .delivered(at: estimate?.day ?? .distantPast) }
        switch milestone {
        case .delivered: return .delivered(at: estimate?.day ?? .distantPast)
        case .outForDelivery: return .outForDelivery
        case .shipped: return .inTransit
        case .ordered, nil: return .preTransit
        }
    }
}

public enum AmazonOrders {
    public static let maxLabelLength = 40

    public static func deliveries(inOrderHistory html: String, base: URL = AmazonPage.orderHistory.url) -> [AmazonDelivery] {
        let cards = html.components(separatedBy: "delivery-carousel-element").dropFirst()
        return cards.compactMap { card in
            guard let link = first(#"<a\b[^>]*class="active-delivery__link"[^>]*>"#, in: card),
                  let href = attribute("href", in: link),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.path().contains("progress-tracker") || url.path().contains("ship-track") else { return nil }
            let label = attribute("aria-label", in: link) ?? ""
            let headline = label.components(separatedBy: ":").first.map(clean) ?? ""
            let thumbnails = thumbnails(in: card)
            let titles = thumbnails.map(\.title)
            let images = images(in: thumbnails, for: titles)
            let order = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name.lowercased() == "orderid" }?.value
            return AmazonDelivery(orderID: order, headline: headline, titles: titles, trackURL: url, images: images)
        }
    }

    private struct Thumbnail {
        var title: String
        var image: URL?
    }

    private static func thumbnails(in html: String) -> [Thumbnail] {
        all(#"<img\b[^>]*>"#, in: html).compactMap { tag -> Thumbnail? in
            guard let title = attribute("alt", in: tag), !title.isEmpty else { return nil }
            let source = attribute("data-a-hires", in: tag) ?? attribute("src", in: tag)
            return Thumbnail(title: title, image: source.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil })
        }
    }

    private static func images(in thumbnails: [Thumbnail], for titles: [String]) -> [String: URL] {
        let wanted = Set(titles)
        var images: [String: URL] = [:]
        for thumbnail in thumbnails where wanted.contains(thumbnail.title) {
            if let image = thumbnail.image { images[thumbnail.title] = image }
        }
        return images
    }

    public static func shipTo(inPage html: String) -> PostalAddress? {
        for block in AmazonScrubber.addressBlocks(in: html) {
            for lines in [block] + joinedCityLines(block) {
                let address = PostalAddress(lines: lines)
                if address.zip != nil, address.street != nil { return address }
            }
        }
        return nil
    }

    private static func joinedCityLines(_ block: [String]) -> [[String]] {
        var candidates: [[String]] = []
        for width in 2...3 where block.count >= width {
            for start in 0...(block.count - width) {
                let joined = block[start..<(start + width)].joined(separator: " ")
                if PostalAddress.cityStateZip(joined) != nil {
                    candidates.append(Array(block[..<start]) + [joined] + Array(block[(start + width)...]))
                }
            }
        }
        return candidates
    }

    public static func package(inTrackPage html: String, now: Date = .now, calendar: Calendar = .current) -> AmazonPackage {
        let headline = first(#"od-status-message[^>]*>(.*?)</h3>"#, in: html, group: 1).map(clean)
        let milestone = first(#"<[^>]*data-last-reached="true"[^>]*>"#, in: html)
            .flatMap { attribute("data-milestone-type", in: $0) }
            .flatMap(AmazonMilestone.init(rawValue:))
        let carrierName = first(#">\s*(?:Shipped with|Delivery facilitated by|Delivered by|Carrier:)\s*([^<]+)<"#, in: html, group: 1).map(clean)
        let trackingNumber = first(#"Tracking ID:?\s*([A-Za-z0-9]+)"#, in: html, group: 1).flatMap(TrackingNumber.init)
        var titles = all(#"a-truncate-full[^"]*">([^<]*)<"#, in: html, group: 1).map(clean)
        let titlesAreListed = !titles.isEmpty
        if titles.isEmpty {
            titles = all(#"<img\b[^>]*>"#, in: html).compactMap { attribute("alt", in: $0) }.filter { !$0.isEmpty }
        }
        var seen = Set<String>()
        titles = titles.filter { seen.insert($0).inserted }
        let images = images(in: thumbnails(in: html), for: titles)
        return AmazonPackage(
            headline: headline,
            milestone: milestone,
            carrierName: carrierName,
            trackingNumber: trackingNumber,
            events: events(in: html, now: now, calendar: calendar),
            titles: titles,
            titlesAreListed: titlesAreListed,
            images: images,
            estimate: headline.flatMap { estimate(from: $0, now: now, calendar: calendar) },
            deliveryPhoto: deliveryPhoto(in: html)
        )
    }

    private static func deliveryPhoto(in html: String) -> URL? {
        guard let tag = first(#"<img\b[^>]*photo-on-delivery-img[^>]*>"#, in: html),
              let source = attribute("data-src", in: tag) ?? attribute("src", in: tag),
              let url = URL(string: source), url.scheme == "https" else { return nil }
        return url
    }

    public static func label(for titles: [String]) -> String? {
        guard let first = titles.first else { return nil }
        let title = withoutHouseBrand(first)
        var short = title
        for separator in [" | ", " - ", " – ", ", ", ": ", " ("] {
            if let range = short.range(of: separator), short.distance(from: short.startIndex, to: range.lowerBound) >= 12 {
                short = String(short[..<range.lowerBound])
            }
        }
        if short.count > maxLabelLength {
            let words = short.split(separator: " ")
            short = ""
            for word in words where short.count + word.count + 1 <= maxLabelLength {
                short += short.isEmpty ? String(word) : " " + word
            }
            if short.isEmpty { short = String(title.prefix(maxLabelLength)) }
        }
        return titles.count > 1 ? "\(short) + \(titles.count - 1) more" : short
    }

    private static func withoutHouseBrand(_ title: String) -> String {
        let brands = ["Grocery", "Essentials", "Saver", "Basics", "Basic Care", "Fresh"].joined(separator: "|")
        guard let prefix = title.range(of: "^Amazon (?:" + brands + "), ", options: .regularExpression) else { return title }
        let rest = String(title[prefix.upperBound...])
        return rest.isEmpty ? title : rest
    }

    public static func estimate(from headline: String, now: Date, calendar: Calendar) -> DeliveryEstimate? {
        guard let day = expectedDay(from: headline, now: now, calendar: calendar) else { return nil }
        guard let window = window(in: headline, on: day, calendar: calendar) else { return .day(day) }
        return .window(window)
    }

    private static func window(in headline: String, on day: Date, calendar: Calendar) -> DateInterval? {
        let time = #"(\d{1,2})(?::(\d{2}))?\s*([AP])\.?M\.?"#
        guard let parts = captures(time + #"\s*[–—-]\s*"# + time, in: headline, count: 6),
              let start = clock(hour: parts[0], minute: parts[1], meridiem: parts[2], on: day, calendar: calendar),
              let end = clock(hour: parts[3], minute: parts[4], meridiem: parts[5], on: day, calendar: calendar),
              start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func clock(hour: String?, minute: String?, meridiem: String?, on day: Date, calendar: Calendar) -> Date? {
        guard let hour = hour.flatMap({ Int($0) }), (1...12).contains(hour),
              let minute = minute.map({ Int($0) }) ?? 0, (0..<60).contains(minute),
              let meridiem else { return nil }
        return calendar.date(bySettingHour: hour % 12 + (meridiem.lowercased() == "p" ? 12 : 0), minute: minute, second: 0, of: day)
    }

    private static func expectedDay(from headline: String, now: Date, calendar: Calendar) -> Date? {
        let text = headline.lowercased()
        guard text.hasPrefix("arriving") || text.hasPrefix("now arriving") || text.hasPrefix("expected") else { return nil }
        let today = calendar.startOfDay(for: now)
        if text.contains("today") { return today }
        if text.contains("tomorrow") { return calendar.date(byAdding: .day, value: 1, to: today) }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let index = weekdays.firstIndex(where: { text.contains($0) }) {
            return calendar.nextDate(after: today, matching: DateComponents(weekday: index + 1), matchingPolicy: .nextTime)
        }
        guard let match = first(#"([A-Za-z]+) (\d{1,2})"#, in: String(headline.dropFirst(8)), groups: [1, 2]),
              let month = month(match[0]), let day = Int(match[1]) else { return nil }
        return nearest(month: month, day: day, to: now, calendar: calendar, after: true)
    }

    static func events(in html: String, now: Date, calendar: Calendar) -> [TrackingEvent] {
        let dayHeader = #"a-color-base">\s*(?:[A-Za-z]+day),\s*([A-Za-z]+)\s+(\d{1,2})\s*</span>"#
        let entry = #"od-vertical-line-wrapper">(.*?)</div>.*?od-tracking-event-description-column[^>]*>\s*<div[^>]*>\s*<span>(.*?)</span>\s*<span>\s*<br>\s*</span>\s*<span[^>]*>(.*?)</span>"#
        let regex = pattern(dayHeader + "|" + entry)
        var day: Date?
        var found: [TrackingEvent] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let monthRange = Range(match.range(at: 1), in: html), let dayRange = Range(match.range(at: 2), in: html) {
                day = month(String(html[monthRange])).flatMap { m in
                    Int(html[dayRange]).flatMap { nearest(month: m, day: $0, to: now, calendar: calendar, after: false) }
                }
                continue
            }
            guard let day,
                  let timeRange = Range(match.range(at: 3), in: html),
                  let summaryRange = Range(match.range(at: 4), in: html),
                  let placeRange = Range(match.range(at: 5), in: html) else { continue }
            let summary = clean(String(html[summaryRange]))
            guard !summary.isEmpty else { continue }
            let place = clean(String(html[placeRange]))
            let time = clean(String(html[timeRange]))
            let occurredAt = clock(time).flatMap { calendar.date(bySettingHour: $0.0, minute: $0.1, second: 0, of: day) } ?? day
            found.append(TrackingEvent(occurredAt: occurredAt, status: classify(summary, at: occurredAt), summary: summary, location: place.isEmpty ? nil : place))
        }
        return found.sorted { $0.occurredAt > $1.occurredAt }
    }

    public static func classify(_ summary: String, at date: Date) -> DeliveryStatus {
        let text = summary.lowercased()
        if text.contains("return"), text.contains("sender") { return .returnedToSender }
        if text.contains("attempt") || text.contains("undeliverable") { return .attemptFailed(reason: summary) }
        if text.contains("out for delivery") || text.contains("driver is nearby") { return .outForDelivery }
        if text.contains("delivered"), !text.contains("will be delivered") { return .delivered(at: date) }
        if text.contains("label created") || text.contains("shipper created") || text.contains("preparing for shipment") { return .preTransit }
        if text.contains("delay") || text.contains("damaged") || text.contains("exception") { return .exception(reason: summary) }
        return .inTransit
    }

    private static func nearest(month: Int, day: Int, to now: Date, calendar: Calendar, after: Bool) -> Date? {
        let year = calendar.component(.year, from: now)
        let candidates = [year - 1, year, year + 1].compactMap { calendar.date(from: DateComponents(year: $0, month: month, day: day)) }
        let today = calendar.startOfDay(for: now)
        let window: (Date) -> Bool = after
            ? { $0 >= calendar.date(byAdding: .day, value: -7, to: today)! }
            : { $0 <= calendar.date(byAdding: .day, value: 2, to: today)! }
        let allowed = candidates.filter(window)
        return allowed.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
    }

    private static func month(_ name: String) -> Int? {
        let lower = name.lowercased()
        guard lower.count >= 3 else { return nil }
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        return names.firstIndex { $0.hasPrefix(lower) || lower.hasPrefix($0) }.map { $0 + 1 }
    }

    private static func clock(_ text: String) -> (Int, Int)? {
        guard let parts = first(#"^(\d{1,2}):(\d{2})\s*([AaPp])\.?[Mm]\.?$"#, in: text, groups: [1, 2, 3]),
              let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return (hour % 12 + (parts[2].lowercased() == "p" ? 12 : 0), minute)
    }

    static func clean(_ fragment: String) -> String {
        var text = fragment.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        first(#"\s"# + name + #"="([^"]*)""#, in: tag, group: 1).map(clean)
    }

    private static func pattern(_ source: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func first(_ source: String, in text: String, group: Int = 0) -> String? {
        first(source, in: text, groups: [group])?.first
    }

    private static func first(_ source: String, in text: String, groups: [Int]) -> [String]? {
        guard let match = pattern(source).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let values = groups.compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        return values.count == groups.count ? values : nil
    }

    private static func captures(_ source: String, in text: String, count: Int) -> [String?]? {
        guard let match = pattern(source).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1...count).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }

    private static func all(_ source: String, in text: String, group: Int = 0) -> [String] {
        pattern(source).matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
    }
}
