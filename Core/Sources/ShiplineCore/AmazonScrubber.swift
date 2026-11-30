import Foundation

public enum AmazonScrubber {
    public static let redaction = "[redacted]"

    private static let hiddenBlocks = pattern(#"<(script|style|noscript|svg|template|textarea)\b[^>]*>.*?</\1\s*>|<!--.*?-->"#)
    private static let formFields = pattern(#"<(?:input|select|option)\b[^>]*>|</(?:select|option)\s*>"#)
    private static let personalOpeningTag = pattern(#"<([a-z][a-z0-9]*)\b[^>]*\b(?:id|class)\s*=\s*["'][^"']*(?:address|recipient|shipto|ship-to|glow-ingress|nav-global-location|accountlist-nav-line-1|nav-greeting-name|header-title-line1)[^"']*["'][^>]*>"#)
    private static let nameTag = pattern(#"fullname|recipient|nav-line-1|glow-ingress-line1|nav-greeting-name|header-title-line1"#)
    private static let anyTag = pattern(#"<[^>]*>"#)
    private static let email = pattern(#"[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}"#)
    private static let phone = pattern(#"(?<![0-9])(?:\+?1[\s.-]?)?\(?[0-9]{3}\)?[\s.-]?[0-9]{3}[\s.-][0-9]{4}(?![0-9])"#)
    private static let voidElements: Set<String> = ["br", "img", "hr", "input", "meta", "link", "source", "wbr"]
    private static let labels: Set<String> = [
        "ship to", "shipping address", "delivery address", "deliver to", "delivering to", "change", "hello, sign in",
        "update location", "united states", "address", "recipient", "account & lists",
    ]
    private static let labelWords: Set<String> = ["hello", "deliver", "delivering", "ship", "sign", "account", "lists", "update", "location"]

    public static func identifiers(in html: String) -> Set<String> {
        let page = replacing(hiddenBlocks, in: html, with: "")
        let text = page as NSString
        var found: Set<String> = []
        for match in personalOpeningTag.matches(in: page, range: NSRange(location: 0, length: text.length)) {
            let element = elementRange(in: text, opening: match)
            let inner = text.substring(with: NSRange(location: NSMaxRange(match.range), length: max(0, NSMaxRange(element) - NSMaxRange(match.range))))
            let isName = nameTag.firstMatch(in: text.substring(with: match.range), range: NSRange(location: 0, length: match.range.length)) != nil
            for segment in segments(of: inner) {
                for part in [segment] + segment.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where isIdentifying(part) {
                    found.insert(part)
                }
                for token in segment.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) {
                    if token.count >= 3, token.contains(where: \.isNumber) { found.insert(token) }
                    if isName, token.count >= 2, token.allSatisfy(\.isLetter), !labelWords.contains(token.lowercased()) { found.insert(token) }
                }
            }
        }
        return found
    }

    public static func addressBlocks(in html: String) -> [[String]] {
        let page = replacing(hiddenBlocks, in: html, with: "")
        let text = page as NSString
        var blocks: [[String]] = []
        var covered = 0
        for match in personalOpeningTag.matches(in: page, range: NSRange(location: 0, length: text.length)) where match.range.location >= covered {
            let element = elementRange(in: text, opening: match)
            covered = NSMaxRange(element)
            let inner = text.substring(with: NSRange(location: NSMaxRange(match.range), length: max(0, NSMaxRange(element) - NSMaxRange(match.range))))
            let lines = segments(of: inner).filter { !labels.contains($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":"))) }
            if !lines.isEmpty { blocks.append(lines) }
        }
        return blocks
    }

    private static func isIdentifying(_ part: String) -> Bool {
        part.count >= 4 && !labels.contains(part.lowercased()) && !labelWords.contains(part.lowercased())
    }

    public static func scrub(_ html: String, identifiers: Set<String>) -> String {
        var page = replacing(hiddenBlocks, in: html, with: "")
        page = replacing(formFields, in: page, with: "")
        page = removingPersonalElements(page)
        page = replacing(email, in: page, with: redaction)
        page = replacing(phone, in: page, with: redaction)
        for identifier in identifiers.sorted(by: { $0.count > $1.count }) {
            let words = identifier.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !words.isEmpty else { continue }
            page = replacing(pattern("(?<![a-z0-9])" + words.joined(separator: #"\s+"#) + "(?![a-z0-9])"), in: page, with: redaction)
        }
        return page
    }

    private static func removingPersonalElements(_ html: String) -> String {
        let text = html as NSString
        var kept = ""
        var cursor = 0
        while let match = personalOpeningTag.firstMatch(in: html, range: NSRange(location: cursor, length: text.length - cursor)) {
            let element = elementRange(in: text, opening: match)
            kept += text.substring(with: NSRange(location: cursor, length: element.location - cursor)) + redaction
            cursor = NSMaxRange(element)
        }
        return kept + text.substring(from: cursor)
    }

    private static func elementRange(in text: NSString, opening: NSTextCheckingResult) -> NSRange {
        let name = text.substring(with: opening.range(at: 1)).lowercased()
        let openingText = text.substring(with: opening.range)
        if voidElements.contains(name) || openingText.hasSuffix("/>") { return opening.range }
        let tags = pattern("<(/?)" + name + #"\b[^>]*?(/?)>"#)
        var depth = 1
        var cursor = NSMaxRange(opening.range)
        while depth > 0, let tag = tags.firstMatch(in: text as String, range: NSRange(location: cursor, length: text.length - cursor)) {
            let closing = tag.range(at: 1).length > 0
            let selfClosing = tag.range(at: 2).length > 0
            if closing { depth -= 1 } else if !selfClosing { depth += 1 }
            cursor = NSMaxRange(tag.range)
        }
        let end = depth == 0 ? cursor : text.length
        return NSRange(location: opening.range.location, length: end - opening.range.location)
    }

    private static func segments(of inner: String) -> [String] {
        replacing(anyTag, in: inner, with: "\n")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .split(separator: "\n")
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
    }

    private static func pattern(_ source: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }
}
