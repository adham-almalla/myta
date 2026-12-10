import Foundation

/// How a setting is shown and what it accepts, from `settings_ui.json`.
public struct SettingSpec: Sendable {
    public let key: String
    public let label: String
    public let note: String?
    public let group: String
    public let control: Control
    public let invert: Bool
    public let userFacing: Bool
    public let confidence: String
    public let products: Set<Int>?
    public let notProducts: Set<Int>

    public init(
        key: String,
        label: String,
        note: String?,
        group: String,
        control: Control,
        invert: Bool,
        userFacing: Bool,
        confidence: String,
        products: Set<Int>? = nil,
        notProducts: Set<Int> = []
    ) {
        self.key = key
        self.label = label
        self.note = note
        self.group = group
        self.control = control
        self.invert = invert
        self.userFacing = userFacing
        self.confidence = confidence
        self.products = products
        self.notProducts = notProducts
    }

    public func offeredOn(_ product: Int?) -> Bool {
        offered(only: products, not: notProducts, product: product)
    }
}

private func offered(only: Set<Int>?, not: Set<Int>, product: Int?) -> Bool {
    guard let product else { return true }
    return !not.contains(product) && (only == nil || only!.contains(product))
}

private let PRODUCT_IDS: [String: Int] = [
    "stella": 257, "hammerhead": 258, "greatwhite": 259, "zebra": 262, "lager": 263, "mako": 264,
    "pylades": 265, "greathammerhead": 266, "topaz": 267, "orca": 268, "oatmeal": 269, "diamond": 514,
    "colada": 770, "tiki": 771, "swiftlet": 1537, "ithaca": 1538, "amethyst": 1793, "solvang": 2049,
]

public func productId(build: String?) -> Int? {
    guard let build else { return nil }
    let parts = build.split(separator: "/")
    guard parts.count > 2 else { return nil }
    let codename = parts[2].split(separator: ":").first?.lowercased() ?? ""
    return PRODUCT_IDS[codename]
}

public enum Control: Sendable {
    public struct Option: Sendable, Hashable {
        public let value: String
        public let label: String
        public let hidden: Bool
        public let detail: String?
        public let products: Set<Int>?
        public let notProducts: Set<Int>

        public init(
            value: String,
            label: String,
            hidden: Bool = false,
            detail: String? = nil,
            products: Set<Int>? = nil,
            notProducts: Set<Int> = []
        ) {
            self.value = value
            self.label = label
            self.hidden = hidden
            self.detail = detail
            self.products = products
            self.notProducts = notProducts
        }

        public func offeredOn(_ product: Int?) -> Bool {
            offered(only: products, not: notProducts, product: product)
        }
    }

    public struct BitField: Sendable {
        public let label: String
        public let shift: Int
        public let width: Int
        public let options: [Option]
    }

    case toggle
    case choice([Option])
    case range(min: Double, max: Double, step: Double, unit: String)
    case number(unit: String, min: Int64?, max: Int64?)
    case duration(unit: String, options: [Int64], min: Int64?, max: Int64?)
    case timestamp(unit: String)
    case text(max: Int, what: String)
    case locale
    case app(role: String, extra: [Option])
    case phoneList(separator: String)
    case bits([BitField])
    case schedule
    case structured(format: String)
    case readOnly(why: String)
}

/// The display order of groups.
public let GROUPS: [String] = [
    "Glasses", "Sound", "Touch and gestures", "Camera", "Video and live", "Meta AI", "Live AI and translation",
    "Calls and messages", "Notifications", "Music and media", "Connectivity", "Health and fitness",
    "Accessibility", "Privacy and data", "Updates and system", "Display", "Neural band gestures",
    "Developer and tests",
]

public func loadSpecs(from url: URL? = nil, bundle: Bundle = .main) -> [String: SettingSpec] {
    let targetUrl = url ?? bundle.url(forResource: "settings_ui", withExtension: "json")
    guard let targetUrl,
          let data = try? Data(contentsOf: targetUrl),
          let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return [:]
    }
    var out: [String: SettingSpec] = [:]
    for obj in array {
        if let spec = parseSpec(obj) {
            out[spec.key] = spec
        }
    }
    return out
}

private var currentLanguage: String {
    Locale.current.language.languageCode?.identifier ?? "en"
}

private func localizedText(_ dict: [String: Any], _ name: String) -> String? {
    if let s = dict["\(name)_\(currentLanguage)"] as? String, !s.isEmpty { return s }
    if let s = dict[name] as? String, !s.isEmpty { return s }
    return nil
}

private func intSet(_ dict: [String: Any], _ name: String) -> Set<Int>? {
    guard let arr = dict[name] as? [Int] else { return nil }
    return Set(arr)
}

private func parseOption(_ o: [String: Any]) -> Control.Option? {
    guard let value = o["value"] as? String, let label = localizedText(o, "label") else { return nil }
    return Control.Option(
        value: value,
        label: label,
        hidden: (o["hidden"] as? Bool) ?? false,
        detail: localizedText(o, "detail"),
        products: intSet(o, "products"),
        notProducts: intSet(o, "not_products") ?? []
    )
}

private func parseSpec(_ o: [String: Any]) -> SettingSpec? {
    guard let key = o["key"] as? String,
          let label = localizedText(o, "label"),
          let group = o["group"] as? String,
          let controlDict = o["control"] as? [String: Any] else {
        return nil
    }
    return SettingSpec(
        key: key,
        label: label,
        note: localizedText(o, "note"),
        group: group,
        control: parseControl(controlDict),
        invert: (o["invert"] as? Bool) ?? false,
        userFacing: (o["user_facing"] as? Bool) ?? false,
        confidence: (o["confidence"] as? String) ?? "low",
        products: intSet(o, "products"),
        notProducts: intSet(o, "not_products") ?? []
    )
}

private func parseControl(_ c: [String: Any]) -> Control {
    let type = (c["type"] as? String) ?? ""
    switch type {
    case "toggle":
        return .toggle
    case "choice":
        let opts = (c["options"] as? [[String: Any]] ?? []).compactMap(parseOption)
        return .choice(opts)
    case "range":
        return .range(
            min: (c["min"] as? NSNumber)?.doubleValue ?? 0,
            max: (c["max"] as? NSNumber)?.doubleValue ?? 100,
            step: (c["step"] as? NSNumber)?.doubleValue ?? 1.0,
            unit: (c["unit"] as? String) ?? ""
        )
    case "duration":
        let opts = (c["options"] as? [NSNumber] ?? []).map(\.int64Value)
        return .duration(
            unit: (c["unit"] as? String) ?? "ms",
            options: opts,
            min: (c["min"] as? NSNumber)?.int64Value,
            max: (c["max"] as? NSNumber)?.int64Value
        )
    case "number":
        return .number(
            unit: (c["unit"] as? String) ?? "",
            min: (c["min"] as? NSNumber)?.int64Value,
            max: (c["max"] as? NSNumber)?.int64Value
        )
    case "timestamp":
        return .timestamp(unit: (c["unit"] as? String) ?? "ms")
    case "text":
        return .text(max: (c["max"] as? Int) ?? 100, what: (c["what"] as? String) ?? "")
    case "locale":
        return .locale
    case "app":
        let extra = (c["extra"] as? [[String: Any]] ?? []).compactMap(parseOption)
        return .app(role: (c["role"] as? String) ?? "", extra: extra)
    case "phone_list":
        return .phoneList(separator: (c["separator"] as? String) ?? ",")
    case "bits":
        let fields = (c["fields"] as? [[String: Any]] ?? []).compactMap { f -> Control.BitField? in
            guard let label = localizedText(f, "label"), let shift = f["shift"] as? Int else { return nil }
            let width = (f["width"] as? Int) ?? 1
            let opts = (f["options"] as? [[String: Any]] ?? []).compactMap(parseOption)
            return Control.BitField(label: label, shift: shift, width: width, options: opts)
        }
        return .bits(fields)
    case "schedule":
        return .schedule
    case "structured":
        return .structured(format: (c["format"] as? String) ?? "")
    default:
        return .readOnly(why: (c["why"] as? String) ?? "")
    }
}

public extension SettingSpec {
    func display(_ value: String?) -> String {
        guard let value else { return "Unknown" }
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch control {
        case .toggle:
            return (asBool(v) != invert) ? "On" : "Off"
        case .choice(let options):
            if let o = options.first(where: { $0.value == v }) {
                if let d = o.detail, d.count <= 24 { return d }
                return o.label
            }
            return v.isEmpty ? "Not set" : v
        case .range(_, _, _, let unit):
            if let d = Double(v) { return formatNumber(d) + unitSuffix(unit) }
            return v
        case .number(let unit, _, _):
            if let d = Double(v) { return formatNumber(d) + unitSuffix(unit) }
            return v
        case .duration(let unit, _, _, _):
            if let n = Int64(v) { return formatDuration(n, unit: unit) }
            return v
        case .timestamp(let unit):
            if let n = Int64(v) { return formatTimestamp(n, unit: unit) }
            return v
        case .locale:
            if v.isEmpty { return "Not set" }
            let loc = localeOf(v)
            return Locale.current.localizedString(forIdentifier: loc.identifier) ?? v
        case .app(_, let extra):
            return extra.first(where: { $0.value == v })?.label ?? (v.isEmpty ? "Not set" : v)
        case .phoneList(let sep):
            let parts = v.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.isEmpty ? "None" : parts.joined(separator: ", ")
        default:
            return v.isEmpty ? "Not set" : v
        }
    }
}

public func formatNumber(_ x: Double) -> String {
    if x == floor(x) && abs(x) < 1e15 {
        return String(Int64(x))
    }
    var s = String(format: "%.2f", x)
    while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) {
        s.removeLast()
    }
    return s
}

public func unitSuffix(_ unit: String) -> String {
    switch unit {
    case "", "count": return ""
    case "%": return "%"
    default: return " \(unit)"
    }
}

public func formatDuration(_ amount: Int64, unit: String) -> String {
    let mult: Int64 = switch unit {
    case "s": 1_000
    case "min": 60_000
    case "h": 3_600_000
    default: 1
    }
    let ms = amount * mult
    if ms == 0 { return "0" }
    if ms < 1_000 { return "\(ms) ms" }
    let parts: [(Int64, String)] = [(86_400_000, "d"), (3_600_000, "h"), (60_000, "min"), (1_000, "s")]
    var rest = ms
    var words: [String] = []
    for (size, name) in parts {
        if rest >= size {
            words.append("\(rest / size) \(name)")
            rest %= size
        }
    }
    return words.prefix(2).joined(separator: " ")
}

public func formatTimestamp(_ amount: Int64, unit: String) -> String {
    if amount <= 0 { return "Not set" }
    let ms = unit == "s" ? amount * 1_000 : amount
    let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
    let fmt = DateFormatter()
    fmt.dateStyle = .medium
    fmt.timeStyle = .short
    return fmt.string(from: date)
}

public func localeOf(_ tag: String) -> Locale {
    Locale(identifier: tag.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-"))
}
