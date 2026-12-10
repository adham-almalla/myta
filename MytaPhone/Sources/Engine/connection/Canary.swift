import Foundation

/// The service the canary asks.
public let SVC_PEER_BUILD_INFO: Int = 100

/// TX: the phone announces itself.
public let MT_PEER_APP_INFO: Int = 1

/// RX: the glasses answer with their build info. This arriving is the canary answering.
public let MT_PEER_DEVICE_INFO: Int = 3

/// Announce on svc100 so the glasses answer with their build info.
public func announcePeerAppInfo(_ connection: DataXConnection) async throws {
    let channel = connection.openChannel(serviceId: SVC_PEER_BUILD_INFO)
    try await connection.send(
        channel,
        payload: Data(),
        messageType: MT_PEER_APP_INFO,
        serviceId: SVC_PEER_BUILD_INFO
    )
}
