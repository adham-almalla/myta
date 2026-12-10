import Foundation

/// AirShield link-setup handshake messages (notes/63).

/// First handshake message: the initiator proposes ECDH parameters.
public struct RequestEncryption: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let publicKey: Data
    public let challenge: Data
    public let ellipticCurve: Int
    public let supportedParameters: Int
    public let keyHint: [Data]
    public let quirks: Int
    public let airshieldVersion: Int

    public init(
        publicKey: Data,
        challenge: Data,
        ellipticCurve: Int = 0,
        supportedParameters: Int = 31,
        keyHint: [Data] = [],
        quirks: Int = 0,
        airshieldVersion: Int = 16
    ) {
        self.publicKey = publicKey
        self.challenge = challenge
        self.ellipticCurve = ellipticCurve
        self.supportedParameters = supportedParameters
        self.keyHint = keyHint
        self.quirks = quirks
        self.airshieldVersion = airshieldVersion
    }

    public func encode() -> Data {
        var parts = Wire.fieldBytes(1, publicKey)
        parts += Wire.fieldBytes(2, challenge)
        parts += Wire.fieldVarint(3, Int64(ellipticCurve))
        parts += Wire.fieldVarint(4, Int64(supportedParameters))
        for hint in keyHint {
            parts += Wire.fieldBytes(5, hint)
        }
        if quirks != 0 { // the official app omits field 6 when it is zero (pair_full.log)
            parts += Wire.fieldVarint(6, Int64(quirks))
        }
        parts += Wire.fieldVarint(7, Int64(airshieldVersion))
        return parts
    }

    public var description: String {
        "RequestEncryption(curve=\(ellipticCurve), params=\(supportedParameters), hints=\(keyHint.count), quirks=\(quirks), version=\(airshieldVersion))"
    }

    public static func decode(_ data: Data) throws -> RequestEncryption {
        let f = try Wire.parse(data)
        return RequestEncryption(
            publicKey: f.bytes(1),
            challenge: f.bytes(2),
            ellipticCurve: Int(f.varint(3)),
            supportedParameters: Int(f.varint(4)),
            keyHint: f.repeatedBytes(5),
            quirks: Int(f.varint(6)),
            airshieldVersion: Int(f.varint(7))
        )
    }
}

/// Second handshake message: the responder accepts and provides the seed and IV.
public struct EnableEncryption: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let publicKey: Data
    public let seed: Data
    public let iv: Data
    /// The sender's preamble sequence counter, an UNSIGNED 32 bit value.
    public let base: Int64
    /// 0x1F, the wire-confirmed value from pair_full.log.
    public let parameters: Int
    public let quirks: Int
    public let phasedLinkSetupSupported: Int
    public let supportedLinkSetupServices: Int64
    public let linkSwitchVersionSupported: Int

    public init(
        publicKey: Data,
        seed: Data,
        iv: Data,
        base: Int64 = 0,
        parameters: Int = 31,
        quirks: Int = 0,
        phasedLinkSetupSupported: Int = 0,
        supportedLinkSetupServices: Int64 = 0,
        linkSwitchVersionSupported: Int = 0
    ) {
        self.publicKey = publicKey
        self.seed = seed
        self.iv = iv
        self.base = base
        self.parameters = parameters
        self.quirks = quirks
        self.phasedLinkSetupSupported = phasedLinkSetupSupported
        self.supportedLinkSetupServices = supportedLinkSetupServices
        self.linkSwitchVersionSupported = linkSwitchVersionSupported
    }

    /// Matches the official app's exact field set (pair_full.log): 1 to 5 always, and 6, 7, 8 and 9
    /// only when non-zero.
    public func encode() -> Data {
        var parts = Wire.fieldBytes(1, publicKey)
        parts += Wire.fieldBytes(2, seed)
        parts += Wire.fieldBytes(3, iv)
        parts += Wire.fieldVarint(4, base)
        parts += Wire.fieldVarint(5, Int64(parameters))
        if quirks != 0 { parts += Wire.fieldVarint(6, Int64(quirks)) }
        if phasedLinkSetupSupported != 0 { parts += Wire.fieldVarint(7, Int64(phasedLinkSetupSupported)) }
        if supportedLinkSetupServices != 0 { parts += Wire.fieldVarintUnsigned(8, supportedLinkSetupServices) }
        if linkSwitchVersionSupported != 0 { parts += Wire.fieldVarint(9, Int64(linkSwitchVersionSupported)) }
        return parts
    }

    public var description: String {
        "EnableEncryption(base=\(base), parameters=\(parameters), quirks=\(quirks), phased=\(phasedLinkSetupSupported), services=\(supportedLinkSetupServices), linkSwitch=\(linkSwitchVersionSupported))"
    }

    public static func decode(_ data: Data) throws -> EnableEncryption {
        let f = try Wire.parse(data)
        return EnableEncryption(
            publicKey: f.bytes(1),
            seed: f.bytes(2),
            iv: f.bytes(3),
            base: f.varint(4),
            parameters: Int(f.varint(5)),
            quirks: Int(f.varint(6)),
            phasedLinkSetupSupported: Int(f.varint(7)),
            supportedLinkSetupServices: f.varint(8),
            linkSwitchVersionSupported: Int(f.varint(9))
        )
    }
}

/// Final handshake message: the encrypted stream is ready.
public struct EndLinkSetup: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// Field 1, state or asMain.
    public let state: Int?
    public let uuid: Data
    public let linkUuid: Data
    public let userData: [Int: Data]

    public init(
        state: Int? = 0,
        uuid: Data = Data(),
        linkUuid: Data = Data(),
        userData: [Int: Data] = [:]
    ) {
        self.state = state
        self.uuid = uuid
        self.linkUuid = linkUuid
        self.userData = userData
    }

    public func encode() -> Data {
        precondition(
            uuid.isEmpty || LinkUuid.isValid(uuid),
            "EndLinkSetup uuid must be an RFC 4122 v4 UUID"
        )
        precondition(
            linkUuid.isEmpty || LinkUuid.isValid(linkUuid),
            "EndLinkSetup linkUuid must be an RFC 4122 v4 UUID"
        )
        var parts = Data()
        if let state { parts += Wire.fieldVarint(1, Int64(state)) }
        if !uuid.isEmpty { parts += Wire.fieldBytes(2, uuid) }
        if !linkUuid.isEmpty { parts += Wire.fieldBytes(3, linkUuid) }
        for (k, v) in userData.sorted(by: { $0.key < $1.key }) {
            parts += Wire.fieldBytes(4, Wire.fieldVarint(1, Int64(k)) + Wire.fieldBytes(2, v))
        }
        return parts
    }

    public var description: String {
        "EndLinkSetup(state=\(String(describing: state)), userData=\(userData.keys.sorted()))"
    }

    public static func decode(_ data: Data) throws -> EndLinkSetup {
        let f = try Wire.parse(data)
        var userData: [Int: Data] = [:]
        for entryBytes in f.repeatedBytes(4) {
            let entry = try Wire.parse(entryBytes)
            userData[Int(entry.varint(1))] = entry.bytes(2)
        }
        return EndLinkSetup(
            state: Int(f.varint(1)),
            uuid: f.bytes(2),
            linkUuid: f.bytes(3),
            userData: userData
        )
    }
}

/// `com.oculus.atc.LinkSetupConfig`, the phased-link-setup service-activation message.
public struct LinkSetupConfig: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let requiredLinkSetupServices: Int64

    public init(requiredLinkSetupServices: Int64 = 0) {
        self.requiredLinkSetupServices = requiredLinkSetupServices
    }

    public func encode() -> Data {
        Wire.fieldVarintUnsigned(1, requiredLinkSetupServices)
    }

    public var description: String {
        "LinkSetupConfig(services=\(requiredLinkSetupServices))"
    }

    public static func decode(_ data: Data) throws -> LinkSetupConfig {
        LinkSetupConfig(requiredLinkSetupServices: try Wire.parse(data).varint(1))
    }
}

/// The 16-byte UUIDs EndLinkSetup carries, and the firmware check they have to pass.
public enum LinkUuid {
    public static func random() -> Data {
        var raw = UUID().uuid
        let bytes = withUnsafeBytes(of: &raw) { Data($0) }
        precondition(isValid(bytes), "UUID() produced a UUID the firmware would reject")
        return bytes
    }

    public static func isValid(_ bytes: Data) -> Bool {
        guard bytes.count == 16 else { return false }
        let s = bytes.startIndex
        return (bytes[s + 6] & 0xF0) == 0x40 && (bytes[s + 8] & 0xC0) == 0x80
    }
}
