import Foundation

public let SVC_ATC: Int = 10
private let MT_JOIN_ACCESS_POINT: Int = 0x1010
public let MT_JOIN_ACCESS_POINT_RESULT: Int = 0x1011
public let MT_LEAVE_ACCESS_POINT: Int = 0x1012

/// Link type 7, HIGH: what media is registered as, and what gets 4096-byte chunks on Wi-Fi.
public let LINK_WIFI: Int = 7

public let BW_UNSPECIFIED: Int = 0
public let BW_20MHZ: Int = 1

public struct JoinResult: Sendable {
    public let status: Int
    public let address: String?
    public let port: Int

    public var ok: Bool { status == 1 && !(address?.isEmpty ?? true) && port > 0 }
    public var statusName: String {
        (0..<JOIN_STATUS.count).contains(status) ? JOIN_STATUS[status] : "status \(status)"
    }
}

private let JOIN_STATUS = [
    "UNKNOWN", "SUCCESS", "INTERNAL_ERROR", "JOIN_FAILED", "UNAVAILABLE", "BAD_INPUT", "TIMED_OUT",
    "CANCELLED", "BUSY", "WIFI_NOT_ENABLED", "THROTTLED_THERMAL", "THROTTLED_LOW_BATTERY",
]

/// JoinAccessPoint: put the glasses on a WPA2 network.
public func joinAccessPoint(
    _ connection: DataXConnection,
    ssid: String,
    passphrase: String,
    bandwidth: Int = BW_UNSPECIFIED
) async throws {
    let payload = ProtoWriter()
        .string(1, ssid)
        .string(2, passphrase)
        .bytes(3, uuidBytes())
        .varint(4, Int64(bandwidth))
        .build()
    try await connection.sendOnService(SVC_ATC, messageType: MT_JOIN_ACCESS_POINT, payload: payload)
}

/// JoinAccessPointResult: 1 status, 2 addresses (NetworkAddress, the address as text in 3), 3 port.
public func parseJoinResult(_ payload: Data) -> JoinResult {
    let f = protoFields(payload)
    let address = (f[2] ?? []).compactMap { $0 as? Data }
        .map { String(decoding: protoFields($0).bytes(3), as: UTF8.self) }
        .first { !$0.isEmpty }
    return JoinResult(status: Int(f.long(1)), address: address, port: Int(f.long(3)))
}

private let MT_CREATE_SOFT_AP: Int = 0x1000
public let MT_SOFT_AP_INFO: Int = 0x1001
public let MT_DESTROY_SOFT_AP: Int = 0x1002
private let BAND_SOFT_AP_2GHZ: Int64 = 1
private let SOFT_AP_CHANNEL: Int64 = 6
private let GLASSES_PORT: Int = 20203

public struct SoftApInfo: Sendable {
    public let status: Int
    public let address: String?
    public let port: Int
    public let ssid: String
    public let password: String

    public var ok: Bool { status == 1 && !(address?.isEmpty ?? true) && !ssid.isEmpty }
    public var statusName: String {
        (0..<SOFT_AP_STATUS.count).contains(status) ? SOFT_AP_STATUS[status] : "status \(status)"
    }
}

private let SOFT_AP_STATUS = ["UNKNOWN", "SUCCESS", "INTERNAL_ERROR", "START_AP_FAILED", "GET_IP_FAILED"]

/// CreateSoftApNetwork: the glasses host a network of their own, 2.4 GHz on channel 6 at 20 MHz.
public func createSoftAp(
    _ connection: DataXConnection,
    ssid: String,
    password: String,
    country: String
) async throws {
    let creds = ProtoWriter().string(1, ssid).string(2, password).build()
    let payload = ProtoWriter()
        .varint(3, BAND_SOFT_AP_2GHZ)
        .varint(4, SOFT_AP_CHANNEL)
        .string(6, country)
        .bytes(7, uuidBytes())
        .bytes(8, creds)
        .varint(9, Int64(BW_20MHZ))
        .build()
    try await connection.sendOnService(SVC_ATC, messageType: MT_CREATE_SOFT_AP, payload: payload)
}

/// Their reply; the credentials they used, else `ssid` and `password`, and port 20203 when they leave it out.
public func parseSoftApInfo(_ payload: Data, ssid: String, password: String) -> SoftApInfo {
    let f = protoFields(payload)
    let address = (f[2] ?? []).compactMap { $0 as? Data }
        .map { String(decoding: protoFields($0).bytes(3), as: UTF8.self) }
        .first { !$0.isEmpty }
        .map { String($0.prefix { $0 != "/" }) }
    let credentials = (f[3] ?? []).compactMap { $0 as? Data }.first.map { protoFields($0) }
    let theirSsid = credentials.map { String(decoding: $0.bytes(1), as: UTF8.self) } ?? ""
    let theirPassword = credentials.map { String(decoding: $0.bytes(2), as: UTF8.self) } ?? ""
    let rawPort = Int(f.long(4))
    return SoftApInfo(
        status: Int(f.long(1)),
        address: address,
        port: rawPort > 0 ? rawPort : GLASSES_PORT,
        ssid: theirSsid.isEmpty ? ssid : theirSsid,
        password: theirPassword.isEmpty ? password : theirPassword
    )
}

private func uuidBytes() -> Data {
    var uuid = UUID().uuid
    return withUnsafeBytes(of: &uuid) { Data($0) }
}
