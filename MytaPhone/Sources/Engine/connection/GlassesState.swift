import Foundation

/// Where the glasses are reached.
public enum GlassesLink: Sendable, Equatable {
    /// CoreBluetooth peripheral UUID string (or Bluetooth address).
    case bluetooth(address: String)
    /// The glasses' socket on Wi-Fi.
    case wifi(host: String, port: Int)
}

/// Which glasses, and how to reach them.
public struct GlassesTarget: Sendable, Equatable {
    public let link: GlassesLink
    public let serial: String

    public init(link: GlassesLink, serial: String) {
        self.link = link
        self.serial = serial
    }
}

/// Everything the app knows about the connection, in one value.
public struct GlassesState: Sendable, Equatable {
    public var target: GlassesTarget?
    public var link: LinkState
    public var reason: String
    public var failure: ConnectFailure?
    public var diagnosis: Diagnosis?
    public var device: DeviceState?
    public var info: DeviceInfo?

    public init(
        target: GlassesTarget? = nil,
        link: LinkState = .disconnected,
        reason: String = "",
        failure: ConnectFailure? = nil,
        diagnosis: Diagnosis? = nil,
        device: DeviceState? = nil,
        info: DeviceInfo? = nil
    ) {
        self.target = target
        self.link = link
        self.reason = reason
        self.failure = failure
        self.diagnosis = diagnosis
        self.device = device
        self.info = info
    }
}
