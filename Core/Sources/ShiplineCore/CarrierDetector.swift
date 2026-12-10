public enum CarrierDetector {
    public static func candidates(for number: TrackingNumber) -> [Carrier] {
        let text = number.value
        let digits = text.allSatisfy(\.isNumber)
        var found: [Carrier] = []

        if isUPS(text) { found.append(.ups) }
        if text.hasPrefix("TBA"), text.count == 15, text.dropFirst(3).allSatisfy(\.isNumber) { found.append(.amazon) }
        if isS10(text) { found.append(.usps) }
        if isOnTrac(text) { found.append(.ontrac) }
        if isLaserShip(text) { found.append(.lasership) }
        if text.hasPrefix("GFUS"), text.count == 18, text.dropFirst(4).allSatisfy(\.isNumber) { found.append(.gofo) }
        if text.hasPrefix("W"), text.count == 11, text.dropFirst().allSatisfy(\.isNumber) { found.append(.appleStore) }

        if digits {
            if isUSPSPackageCode(text) || LabelScan.uspsPackageCode(inRoutingBarcode: text) != nil { found.append(.usps) }
            if text.count == 12 || (text.count == 15 && mod10(text)) || (text.count == 22 && text.hasPrefix("96"))
                || LabelScan.fedExTrackingNumber(inBarcode: text) != nil { found.append(.fedex) }
            if text.count == 20, text.hasPrefix("96") || text.hasPrefix("00") { appendOnce(.fedex, to: &found) }
            if text.count == 10, mod7(text) { found.append(.dhl) }
        }
        return found
    }

    public static func detect(_ number: TrackingNumber) -> Carrier? {
        let found = candidates(for: number)
        return found.count == 1 ? found[0] : nil
    }

    static func isUSPSPackageCode(_ text: String) -> Bool {
        [20, 22, 26].contains(text.count) && text.hasPrefix("9") && text.allSatisfy(\.isNumber) && mod10(text)
    }

    private static func appendOnce(_ carrier: Carrier, to list: inout [Carrier]) {
        if !list.contains(carrier) { list.append(carrier) }
    }

    private static func isUPS(_ text: String) -> Bool {
        guard text.hasPrefix("1Z"), text.count == 18, let check = text.last?.wholeNumberValue else { return false }
        let values = text.dropFirst(2).dropLast().map { character in
            character.wholeNumberValue ?? Int((character.asciiValue! - 65 + 2) % 10)
        }
        let sum = values.enumerated().reduce(0) { $0 + ($1.offset.isMultiple(of: 2) ? $1.element : 2 * $1.element) }
        return (10 - sum % 10) % 10 == check
    }

    private static func isS10(_ text: String) -> Bool {
        let characters = Array(text)
        guard characters.count == 13, text.hasSuffix("US"),
              characters[0].isLetter, characters[1].isLetter else { return false }
        let digits = characters[2..<11].compactMap(\.wholeNumberValue)
        guard digits.count == 9 else { return false }
        let sum = zip(digits.prefix(8), [8, 6, 4, 2, 3, 5, 9, 7]).reduce(0) { $0 + $1.0 * $1.1 }
        let remainder = 11 - sum % 11
        let check = remainder == 10 ? 0 : remainder == 11 ? 5 : remainder
        return check == digits[8]
    }

    private static func isOnTrac(_ text: String) -> Bool {
        (text.hasPrefix("C") || text.hasPrefix("D")) && text.count == 15 && text.dropFirst().allSatisfy(\.isNumber)
    }

    private static func isLaserShip(_ text: String) -> Bool {
        if text.hasPrefix("1LS"), (10...24).contains(text.count) { return true }
        let characters = Array(text)
        return characters.count == 12 && text.hasPrefix("L")
            && characters[1].isLetter && characters[2..<10].allSatisfy(\.isNumber) && characters[10...].allSatisfy(\.isLetter)
    }

    private static func mod10(_ text: String) -> Bool {
        let digits = text.compactMap(\.wholeNumberValue)
        let sum = digits.dropLast().reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        return (10 - sum % 10) % 10 == digits.last
    }

    private static func mod7(_ text: String) -> Bool {
        guard let body = Int(text.dropLast()), let check = text.last?.wholeNumberValue else { return false }
        return body % 7 == check
    }
}
