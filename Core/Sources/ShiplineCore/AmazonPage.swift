import Foundation

public enum AmazonPageKind: String, Hashable, Sendable {
    case orderHistory = "order-history"
    case orderDetails = "order-details"
    case trackPackage = "track-package"
}

public struct AmazonPage: Hashable, Sendable {
    public var kind: AmazonPageKind
    public var url: URL

    public init(kind: AmazonPageKind, url: URL) {
        self.kind = kind
        self.url = url
    }

    public static let orderHistory = AmazonPage(kind: .orderHistory, url: URL(string: "https://www.amazon.com/gp/css/order-history")!)

    public static func followUps(fromLinks links: [String], limit: Int = 3) -> [AmazonPage] {
        let pages = links.compactMap { link -> AmazonPage? in
            guard let url = URL(string: link), url.scheme == "https", url.host()?.hasSuffix("amazon.com") == true else { return nil }
            let path = url.path().lowercased()
            if path.contains("ship-track") || path.contains("progress-tracker") { return AmazonPage(kind: .trackPackage, url: url) }
            if path.contains("order-details") { return AmazonPage(kind: .orderDetails, url: url) }
            return nil
        }
        var seen: Set<URL> = []
        let unique = pages.filter { seen.insert($0.url).inserted }
        return [AmazonPageKind.trackPackage, .orderDetails].flatMap { kind in unique.filter { $0.kind == kind }.prefix(limit) }
    }

    public static func isSignIn(_ url: URL) -> Bool {
        url.path().contains("/ap/signin") || url.path().contains("/ap/mfa") || url.path().contains("/ap/cvf")
    }
}
