import Foundation

/// The byte pipe under AirShield.
public protocol Transport: Sendable {
    /// Open the link. Throws `TransportConnectException` with a reason if it will not open.
    func connect() async throws

    /// Send one SDU.
    func send(_ frame: Data) async throws

    /// Return exactly one SDU. Suspends until a whole one arrives.
    func receive() async throws -> Data

    /// Close the link, and end any read waiting on it. Safe to call twice.
    func close()
}

/// The peer closed the link, or this end did.
public struct TransportClosedException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let cause: Error?
    public var description: String { message }

    public init(_ message: String, cause: Error? = nil) {
        self.message = message
        self.cause = cause
    }
}

/// A leading byte that belongs to neither framing on this link.
public struct TransportUnframeableException: Error, CustomStringConvertible, Sendable {
    public let leadingByte: Int
    public var description: String { String(format: "unframeable leading byte 0x%02x", leadingByte) }

    public init(_ leadingByte: Int) {
        self.leadingByte = leadingByte
    }
}

/// Why a link would not open.
public enum ConnectFailure: Sendable, Equatable {
    /// No Bluetooth on this phone at all.
    case bluetoothUnsupported
    /// There is a radio and it is turned off.
    case bluetoothOff
    /// The app has not been given the Bluetooth permission.
    case permissionRefused
    /// The address is not an address. A bug or a bad config, never the user's doing.
    case badAddress
    /// The glasses are not bonded to this phone, so L2CAP/RFCOMM will not open.
    case notPaired
    /// Everything was in place and nothing answered. Asleep, in the case, out of range.
    case noAnswer
}

/// The link would not open, and `failure` says what a person could do about it.
public struct TransportConnectException: Error, CustomStringConvertible, Sendable {
    public let failure: ConnectFailure
    public let message: String
    public let cause: Error?
    public var description: String { message }

    public init(_ failure: ConnectFailure, _ message: String, cause: Error? = nil) {
        self.failure = failure
        self.message = message
        self.cause = cause
    }
}
