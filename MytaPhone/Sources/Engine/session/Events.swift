import Foundation

/// What the session tells the rest of the app.
public protocol SessionEvent: Sendable {}

/// Where the link is.
public enum LinkState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case linkSetup
    case trust
    case ready
    case lost
}

/// The link moved. `reason` is filled in on `LinkState.lost` and empty otherwise.
public struct LinkStateChanged: SessionEvent, Equatable, Sendable, CustomStringConvertible {
    public let state: LinkState
    public let reason: String

    public init(state: LinkState, reason: String = "") {
        self.state = state
        self.reason = reason
    }

    public var description: String {
        "LinkStateChanged(\(state), '\(reason)')"
    }
}

/// One message from a service, undecoded.
public struct ServiceData: SessionEvent, Equatable, Sendable, CustomStringConvertible {
    public let serviceId: Int
    public let messageType: Int
    public let payload: Data

    public init(serviceId: Int, messageType: Int, payload: Data) {
        self.serviceId = serviceId
        self.messageType = messageType
        self.payload = payload
    }

    public var description: String {
        String(format: "ServiceData(service=%d, type=0x%04x, %d bytes)", serviceId, messageType, payload.count)
    }
}

/// Something went wrong and the link did not necessarily end.
public struct ProtocolError: SessionEvent, Equatable, Sendable, CustomStringConvertible {
    public let detail: String
    public let frame: Data

    public init(detail: String, frame: Data = Data()) {
        self.detail = detail
        self.frame = frame
    }

    public var description: String {
        "ProtocolError(\(detail))"
    }
}

/// One SDU, as it went over the wire.
public struct WireFrame: SessionEvent, Equatable, Sendable, CustomStringConvertible {
    public let outbound: Bool
    public let data: Data

    public init(outbound: Bool, data: Data) {
        self.outbound = outbound
        self.data = data
    }

    public var description: String {
        "WireFrame(\(outbound ? "tx" : "rx"), \(data.count) bytes)"
    }
}

/// A connect attempt failed, and `failure` says what a person could do about it.
public struct ConnectFailed: SessionEvent, Equatable, Sendable, CustomStringConvertible {
    public let failure: ConnectFailure

    public init(failure: ConnectFailure) {
        self.failure = failure
    }

    public var description: String {
        "ConnectFailed(\(failure))"
    }
}
