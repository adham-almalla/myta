import Foundation

/// What the app knows about one identity.
public struct IdentityBundle: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// The owner key, PEM encoded, exactly as the desktop wrote it.
    public let privateKeyPem: Data
    public let glassesAddress: String
    public let serial: String
    public let createdAt: String
    /// How this identity was obtained: `change-owner`, `extracted` or `imported`.
    public let provenance: String
    public let state: String

    public init(
        privateKeyPem: Data,
        glassesAddress: String,
        serial: String,
        createdAt: String,
        provenance: String,
        state: String
    ) {
        self.privateKeyPem = privateKeyPem
        self.glassesAddress = glassesAddress
        self.serial = serial
        self.createdAt = createdAt
        self.provenance = provenance
        self.state = state
    }

    public func withState(_ state: String) -> IdentityBundle {
        IdentityBundle(
            privateKeyPem: privateKeyPem,
            glassesAddress: glassesAddress,
            serial: serial,
            createdAt: createdAt,
            provenance: provenance,
            state: state
        )
    }

    public var description: String {
        "IdentityBundle(serial=\(serial), address=\(glassesAddress), state=\(state), provenance=\(provenance), key=\(privateKeyPem.count)B)"
    }
}

/// The recorded state of a bundle, explicit rather than inferred.
public enum BundleState {
    public static let UNPROVISIONED = "unprovisioned"
    public static let UNVERIFIED = "unverified"
    public static let VERIFIED = "verified"
    public static let EVICTED = "evicted"
}

/// The timestamp format the store records, from `bundle.py`'s `now_iso`.
public func nowIso(date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return formatter.string(from: date)
}

/// The JSON shape, which is a wire format rather than an internal detail.
struct BundleJson: Codable {
    let privateKeyPem: String
    let glassesAddress: String
    let serial: String
    let createdAt: String
    let provenance: String
    let state: String

    enum CodingKeys: String, CodingKey {
        case privateKeyPem = "private_key_pem"
        case glassesAddress = "glasses_address"
        case serial = "serial"
        case createdAt = "created_at"
        case provenance = "provenance"
        case state = "state"
    }
}

extension IdentityBundle {
    func toJsonModel() -> BundleJson {
        BundleJson(
            privateKeyPem: privateKeyPem.base64EncodedString(),
            glassesAddress: glassesAddress,
            serial: serial,
            createdAt: createdAt,
            provenance: provenance,
            state: state
        )
    }
}

extension BundleJson {
    func toBundle() throws -> IdentityBundle {
        guard let pemData = Data(base64Encoded: privateKeyPem) else {
            throw CredentialsException("invalid base64 in private_key_pem")
        }
        return IdentityBundle(
            privateKeyPem: pemData,
            glassesAddress: glassesAddress,
            serial: serial,
            createdAt: createdAt,
            provenance: provenance,
            state: state
        )
    }
}

public func bundleToJson(_ bundle: IdentityBundle) throws -> String {
    let data = try JSONEncoder().encode(bundle.toJsonModel())
    return String(decoding: data, as: UTF8.self)
}

public func bundleFromJson(_ text: String) throws -> IdentityBundle {
    let model = try JSONDecoder().decode(BundleJson.self, from: Data(text.utf8))
    return try model.toBundle()
}

public func bundlesToJson(_ bundles: [IdentityBundle]) throws -> String {
    let data = try JSONEncoder().encode(bundles.map { $0.toJsonModel() })
    return String(decoding: data, as: UTF8.self)
}

public func bundlesFromJson(_ text: String) throws -> [IdentityBundle] {
    let models = try JSONDecoder().decode([BundleJson].self, from: Data(text.utf8))
    return try models.map { try $0.toBundle() }
}
