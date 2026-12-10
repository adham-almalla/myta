import Foundation

/// The glasses' device info service, where the phone sets their clock.
public let SVC_DEVICE_INFO: Int = 22

/// TX: DeviceInfoRequest {1: Timestamp {1: seconds, 2: nanos}, 2: time zone id, 3: request uuid}.
public let MT_DEVICE_INFO_REQUEST: Int = 1

/// Set the glasses' clock and time zone to the phone's, as the Meta app does on every connect.
public func syncClock(
    _ connection: DataXConnection,
    nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    zone: String = TimeZone.current.identifier
) async throws {
    var uuid = UUID().uuid
    let requestId = withUnsafeBytes(of: &uuid) { Data($0) }
    var sec = nowMillis / 1000
    var rem = nowMillis % 1000
    if rem < 0 {
        sec -= 1
        rem += 1000
    }
    let nanos = rem * 1_000_000
    let timestamp = Wire.fieldVarint(1, sec) + Wire.fieldVarint(2, nanos)
    let payload = Wire.fieldBytes(1, timestamp) + Wire.fieldBytes(2, Data(zone.utf8)) + Wire.fieldBytes(3, requestId)
    let channel = connection.openChannel(serviceId: SVC_DEVICE_INFO)
    try await connection.send(channel, payload: payload, messageType: MT_DEVICE_INFO_REQUEST, serviceId: SVC_DEVICE_INFO)
}
