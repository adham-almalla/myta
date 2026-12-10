import Foundation

/// Protocol constants: BLE identifiers, PSM, service ids, message types.

// --- BLE discovery and GATT (notes/10) --------------------------------------

/// Manufacturer-data company id, Meta Platforms.
public let META_COMPANY_ID: Int = 0x01AB

/// The advertised service UUID, 16-bit 0xFD5F.
public let SERVICE_UUID: String = "0000fd5f-0000-1000-8000-00805f9b34fb"

/// Read this characteristic to get the L2CAP CoC PSM.
public let PSM_CHAR_UUID: String = "05acbe9f-6f61-4ca9-80bf-c8bbb52991c0"

public let RELAY_PSM_CHAR_UUID: String = "06eaf36d-40ee-427c-80d6-009d0f6d1e06"

/// Device Info, firmware revision.
public let FIRMWARE_CHAR_UUID: String = "00002a26-0000-1000-8000-00805f9b34fb"

/// What to request. The effective payload is the MTU less 3.
public let GATT_MTU: Int = 512

// Product ids, manufacturer data bytes 0 and 1, little endian.

/// 0x0101, Ray-Ban Stories, gen 1.
public let PRODUCT_ID_STELLA: Int = 257

/// 0x0102, Ray-Ban Meta (2023). Gen 2 is 266, "GreatSupernova".
public let PRODUCT_ID_SUPERNOVA: Int = 258

/// 0x0103, Meta Ray-Ban Display.
public let PRODUCT_ID_HYPERNOVA: Int = 259

/// 0x0601, the EMG wristband.
public let PRODUCT_ID_CERES: Int = 1537

/// DataX message ceiling, imposed by the 14-bit length field (notes/66).
public let DATAX_MAX_MESSAGE: Int = 16383

/// The BLE key exchange curve. It is NOT x25519.
public let EC_CURVE: String = "secp256r1"

/// Field 3 of identity.EnableTrust and EnableTrustEC is `provisioningCapabilities`, a varint.
public let RESIGN_PROVISIONING_CAPABILITIES: Int = 2

/// Legacy alias of `RESIGN_PROVISIONING_CAPABILITIES`. Same wire value.
public let RESIGN_KEYTYPE_EC_P256: Int = 2

/// Legacy alias of `RESIGN_PROVISIONING_CAPABILITIES`.
public let RESIGN_KEYTYPE_ED25519: Int = 2

/// AirShield substream frame type: the top two bits of the one-byte stream header `[2-bit type | 6-bit stream-id (0..63)]`.
public enum FrameType: Int, Sendable, CaseIterable {
    /// Encrypted application data.
    case data = 0x40

    /// Cleartext stream control, such as stream 0 LOST. The handshake is bare DataX, not this.
    case command = 0x80

    public static func from(_ value: Int) -> FrameType? {
        allCases.first { $0.rawValue == value }
    }
}

/// Relay substream control codes: the body of a COMMAND frame `[0x80|stream_id][code]`.
public enum StreamCommand: Int, Sendable, CaseIterable {
    case open = 0
    case lost = 1
    case rejected = 2
    case noRoute = 3
    case openToAdvertise = 4
    case connect = 5

    /// Long form: `code or 0x80`, then a two-byte length, then a payload of up to 1024 bytes.
    case advertisement = 0x80

    public static func from(_ value: Int) -> StreamCommand? {
        allCases.first { $0.rawValue == value }
    }
}

/// COMMAND-frame message types on serviceId 5, link setup.
public enum LinkSetupMsgType: Int, Sendable, CaseIterable {
    case requestEncryption = 1
    case enableEncryption = 2
    case linkSetupConfig = 3
    case endLinkSetup = 0x1000

    public static func from(_ value: Int) -> LinkSetupMsgType? {
        allCases.first { $0.rawValue == value }
    }
}

/// Client-relevant DataX service ids.
public enum ServiceId: Int, Sendable, CaseIterable {
    case linkSetup = 5
    case manifest = 8
    case relay = 9
    /// LinkManager2: WiFi, SoftAP and NAN, plus the constellation-manifest INSTALL.
    case atcLinkmgr = 10
    case atcPairing = 14
    /// Oxide.
    case assistant = 15
    case deviceInfo = 22
    case constellation = 25
    /// `smartglasses_appmanager`; carries device status (notes/60).
    case status = 28
    case firmwareOta = 29
    case settings = 31
    /// Ownership and trust, svc36.
    case identity = 36
    case airshieldAuth = 54
    case constellationAuth = 79
    /// `wireless_input_service` in the firmware's registry.
    case wirelessInput = 52822

    public static func from(_ value: Int) -> ServiceId? {
        allCases.first { $0.rawValue == value }
    }
}

/// svc36 message types.
public enum IdentityMsgType: Int, Sendable, CaseIterable {
    /// 4096. phone to glasses TX trust `{1: SHA256(app_pubkey)(32), 2: ECDSA sig(64), 3: provisioningCapabilities = 2}`.
    case enableTrust = 0x1000
    /// 4097. glasses to phone RX trust `{1: keyHint, 2: sig(64), 3: provisioningCapabilities}`.
    case enableTrustEc = 0x1001
    /// 8192. Request, empty body.
    case skipChallenge = 0x2000
    /// 8193. Response `{1: nonce(16)}`, the device nonce or challenge.
    case skipChallengeAck = 0x2001
    /// 8194. ServerPendingOwnershipReceipt `{1: sig(256), 2: json}`.
    case startChangeOwnerReq = 0x2002
    /// 8195. DevicePendingOwnershipReceipt `{1: sig(512), 2: json plus cert}`.
    case startChangeOwnerResp = 0x2003
    /// 8196. ServerFinalOwnershipReceipt `{1: sig(256), 2: json}`.
    case finishChangeOwnerReq = 0x2004
    /// 8197. Acknowledgement, empty body.
    case finishChangeOwnerResp = 0x2005
    /// 12288. Request, empty body.
    case identityRequest = 0x3000
    /// 12289. `{1: cert(DER), 2: serial, 4: flag}`.
    case identityResponse = 0x3001
    case nuxRegistrationChallenge = 0x4000
    case nuxRegistrationChallengeResponse = 0x4001
    case nuxInstallDeviceIdentity = 0x4002
    case nuxInstallDeviceIdentityResponse = 0x4003
    /// 20480. ManifestKey `{1: device EC pubkey}`, stored after RX trust.
    case manifestKey = 0x5000
    /// 20481. Sent by the receiver of a 4096 after verifying it. Empty body.
    case enableEcAuth = 0x5001

    public static let sessionConfirm: Int = 0x5000
    public static let sessionConfirmAck: Int = 0x5001

    public static func from(_ value: Int) -> IdentityMsgType? {
        allCases.first { $0.rawValue == value }
    }
}

/// svc36 channel STATUS and verdict codes.
public enum IdentityStatus: Int, Sendable, CaseIterable {
    case success = 0x1000
    case failure = 0x1001
    case notSupported = 0x1002
    case unavailable = 0x1003
    case keyNotFound = 0x1010
    case invalidReceipt = 0x1040
    case invalidNonce = 0x1041
    case invalidUserId = 0x1042
    case invalidAppIdentity = 0x1043
    case invalidSignature = 0x1044
    case invalidTime = 0x1045

    public static func from(_ value: Int) -> IdentityStatus? {
        allCases.first { $0.rawValue == value }
    }
}

/// svc79, constellationauth, message types.
public enum ConstellationAuthMsgType: Int, Sendable, CaseIterable {
    case enableTrust = 1
    case manifestFileTransferData = 2
    case manifestFileTransferDone = 3
    case manifestFileTransferComplete = 4

    public static func from(_ value: Int) -> ConstellationAuthMsgType? {
        allCases.first { $0.rawValue == value }
    }
}

/// svc10, LinkManager2, manifest-install message types.
public enum ManifestFeatureMsgType: Int, Sendable, CaseIterable {
    case manifestFileTransferData = 4122
    /// Removed on-device. Do NOT send it: the glasses answer error 0xd003.
    case manifestFileTransferDone = 4123
    case manifestFileTransferComplete = 4126
    case setManifestAuthorityKey = 4127
    case getManifestVersion = 4144
    case manifestVersionInfo = 4145

    public static func from(_ value: Int) -> ManifestFeatureMsgType? {
        allCases.first { $0.rawValue == value }
    }
}

/// svc79 DataX error and status codes.
public enum ConstellationAuthStatus: Int, Sendable, CaseIterable {
    case failure = 1
    case invalidManifest = 2
    case needManifest = 3
    case invalidPeer = 4
    case manifestOutOfDate = 5

    public static func from(_ value: Int) -> ConstellationAuthStatus? {
        allCases.first { $0.rawValue == value }
    }
}
