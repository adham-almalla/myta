import Foundation

/// svc70, the glasses' calls and texts service. "Hey Meta, call Nico" finds Nico's number in the glasses' own
/// contacts and comes here as OUTGOING_CALL_REQUEST (4) {1 provider, 2 callee, 7 request id}, answered by
/// OUTGOING_CALL_RESPONSE (10) {1 request id, 2 result, 3 error}. The rest is answered as the Meta app does:
/// call state 3 → 9, answer 38 → 39, health 59 → 60, and the acks 6 → 15, 13 → 14, 22 → 36.
public let SVC_CALLS = 70
public let PROVIDER_WHATSAPP = 2
public let PROVIDER_NATIVE = 3

public final class CallControl: Responder, @unchecked Sendable {
    public enum CallState: Int64, Sendable { case ringing = 1, active = 3 }

    private let log: @Sendable (String) -> Void
    private let place: @Sendable (_ provider: Int, _ callee: String) async -> String?
    private let state: @Sendable () -> CallState?
    private let lock = NSLock()
    private var seen: Set<Int> = []

    /// `place` starts a call, or says why it can't (nil when it started). `state` is the phone's own call, if any.
    public init(log: @escaping @Sendable (String) -> Void,
                place: @escaping @Sendable (_ provider: Int, _ callee: String) async -> String?,
                state: @escaping @Sendable () -> CallState? = { nil }) {
        self.log = log
        self.place = place
        self.state = state
    }

    public func respond(message: DataXMessage, connection: DataXConnection) async throws {
        if message.info.flags.isClosed { return }
        let reply = DataXConnection.mirror(message.info.channelId)
        guard let request = try? Wire.parse(message.payload) else { return }
        func send(_ type: Int, _ body: Data) async { try? await connection.send(reply, payload: body, messageType: type) }
        switch message.info.messageType {
        case 4:
            let provider = Int(request.varint(1))
            let callee = String(decoding: request.bytes(2), as: UTF8.self)
            log("The glasses asked to call \(redact(callee))" + (provider == PROVIDER_WHATSAPP ? " on WhatsApp" : ""))
            let error: String? = (provider == PROVIDER_NATIVE || provider == PROVIDER_WHATSAPP)
                ? await place(provider, callee) : "Calls on this provider are not supported"
            log(error.map { "Call not started: \($0)" } ?? "Call started")
            var body = Wire.fieldBytes(1, request.bytes(7)) + Wire.fieldVarint(2, error == nil ? 1 : 12)
            if let error { body += Wire.fieldBytes(3, Data(error.utf8)) }
            await send(10, body)
        case 3:
            // GetCallStatesResponse {1 CallState {1 call id, 2 provider, 3 state}}.
            let body = state().map {
                Wire.fieldBytes(1, Wire.fieldBytes(1, Data("cellular".utf8)) + Wire.fieldVarint(2, Int64(PROVIDER_NATIVE)) + Wire.fieldVarint(3, $0.rawValue))
            } ?? Data()
            await send(9, body)
        case 38:
            // iOS lets no app answer a call; the glasses' own button answers it over Bluetooth.
            await send(39, Wire.fieldBytes(1, request.bytes(2)) + Wire.fieldVarint(2, 0))
        case 59:
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            await send(60, Wire.fieldBytes(1, request.bytes(1)) + Wire.fieldVarint(2, 1) + Wire.fieldVarint(4, 1) +
                       Wire.fieldVarint(5, 1) + Wire.fieldVarint(6, now) + Wire.fieldVarint(7, now))
        case 6: await send(15, Data())
        case 13: await send(14, Data())
        case 22: await send(36, Data())
        default:
            let type = message.info.messageType
            if lock.withLock({ seen.insert(type).inserted }) { log("Glasses calls service asked \(type)") }
        }
    }

    /// The last digits only, for the log.
    private func redact(_ number: String) -> String {
        number.count > 4 ? "…" + number.suffix(4) : number
    }
}
