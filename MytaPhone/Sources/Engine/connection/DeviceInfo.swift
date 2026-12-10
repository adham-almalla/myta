import Foundation

/// svc100 (peer_build_info) device identity: build fingerprint and serial.
public struct DeviceInfo: Equatable, Sendable {
    public let build: String
    public let serial: String
    public let deviceUuid: String
    public let model: String

    public init(build: String, serial: String, deviceUuid: String = "", model: String = "") {
        self.build = build
        self.serial = serial
        self.deviceUuid = deviceUuid
        self.model = model
    }
}

private func uuidShaped(_ text: String) -> Bool {
    text.count == 36 && text.split(separator: "-", omittingEmptySubsequences: false).map(\.count) == [8, 4, 4, 4, 12]
}

/// Decode a svc100/3 DeviceInfo push.
public func decodePeerDeviceInfo(_ payload: Data) throws -> DeviceInfo {
    let fields = try Wire.parse(payload)
    let deviceUuid = String(data: fields.bytes(4), encoding: .isoLatin1) ?? ""
    return DeviceInfo(
        build: String(data: fields.bytes(1), encoding: .isoLatin1) ?? "",
        serial: String(data: fields.bytes(2), encoding: .isoLatin1) ?? "",
        deviceUuid: uuidShaped(deviceUuid) ? deviceUuid : "",
        model: String(data: fields.bytes(8), encoding: .isoLatin1) ?? ""
    )
}
