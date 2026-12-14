import Foundation

/// The glasses' contact store: RLDrive namespace contacts_native, objects of type "contact" keyed by the
/// phone's contact id, each a FlexBuffers map as the Meta app writes it. "Hey Meta, call <name>" finds the
/// number here, and incoming messages and calls are announced by these names.
public struct GlassesContact: Sendable, Equatable {
    public struct Number: Sendable, Equatable {
        /// 0 work, 1 home, 2 mobile, 3 other.
        public let type: Int
        public let countryCode: String
        public let label: String
        public let number: String
        public init(type: Int, countryCode: String, label: String, number: String) {
            self.type = type
            self.countryCode = countryCode
            self.label = label
            self.number = number
        }
    }
    public let id: String
    public let name: String
    public let numbers: [Number]
    public let favorite: Bool
    public let nicknames: [String]
    public init(id: String, name: String, numbers: [Number], favorite: Bool = false, nicknames: [String] = []) {
        self.id = id
        self.name = name
        self.numbers = numbers
        self.favorite = favorite
        self.nicknames = nicknames
    }
}

public let TYPE_CONTACT = "contact"
public let CONTACTS_NATIVE = "contacts_native"

/// The Meta app's layout: phoneNumbers is "type,calling code,number,,label" per number, joined by ";".
public func encodeContact(_ c: GlassesContact) -> Data {
    flexMap([
        ("name", .string(c.name)),
        ("nicknames", .string(c.nicknames.map(csv).joined(separator: ";"))),
        ("relationship", .string("")),
        ("phoneNumbers", .string(c.numbers.map {
            [typeName($0.type), $0.countryCode, $0.number, "", csv($0.label)].joined(separator: ",")
        }.joined(separator: ";"))),
        ("contactType", .int(0)),
        ("isFavorite", .bool(c.favorite)),
        ("profilePictureUri", .string("")),
        ("shareableEncryptedChatID", .string("")),
        ("scoreSharedAt", .int(0)),
        ("isE2EE", .bool(false)),
        ("groupParticipants", .string("")),
    ])
}

public func contactObject(_ c: GlassesContact) -> PushObject {
    PushObject(uri: c.id, type: TYPE_CONTACT, data: encodeContact(c))
}

/// The Meta app writes the type by name: CUSTOM for anything but work, home and mobile.
private func typeName(_ type: Int) -> String {
    switch type { case 0: return "WORK"; case 1: return "HOME"; case 2: return "CELL"; default: return "CUSTOM" }
}

private func csv(_ s: String) -> String {
    s.contains(where: { $0 == "," || $0 == ";" || $0 == "\"" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
}

/// A number as dialled: digits with a leading + kept, "00" read as +.
public func dialable(_ raw: String) -> String {
    var s = raw.filter { $0.isNumber || $0 == "+" }
    if s.hasPrefix("00") { s = "+" + s.dropFirst(2) }
    if let first = s.first { s = String(first) + s.dropFirst().filter(\.isNumber) }
    return s
}

/// The calling code of an international number ("+971…" → "971"); "" for a local one.
/// Calling codes are prefix-free: 1 and 7 alone, these two-digit ones, the rest three digits.
public func callingCode(_ number: String) -> String {
    guard number.hasPrefix("+") else { return "" }
    let d = number.dropFirst()
    guard let first = d.first else { return "" }
    if first == "1" || first == "7" { return String(first) }
    let two = String(d.prefix(2))
    return TWO_DIGIT_CODES.contains(two) ? two : String(d.prefix(3))
}

private let TWO_DIGIT_CODES = Set(("20 27 30 31 32 33 34 36 39 40 41 43 44 45 46 47 48 49 51 52 53 54 55 56 57 58 " +
    "60 61 62 63 64 65 66 81 82 84 86 90 91 92 93 94 95 98").split(separator: " ").map(String.init))
