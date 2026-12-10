import Foundation

public enum VideoKind: String, CaseIterable, Sendable {
    case video = "video"
    case hyperlapse = "hyperlapse"

    public static func of(_ name: String?) -> VideoKind {
        allCases.first { $0.rawValue == name } ?? .video
    }
}

/// The glasses' camera, worked from the phone as their capture button would: svc28 SNIntent (2300).
public final class Shutter: @unchecked Sendable {
    private let connection: GlassesConnection
    private let notesBroadcast = Broadcast<String>()
    public func notesStream() -> AsyncStream<String> { notesBroadcast.stream() }

    private static let SVC_COMPANION = 28
    private static let MT_SNINTENT = 2300
    private static let ANSWER_MS: UInt64 = 5_000
    private static let PHOTO_STARTED = "CAPTURE_PHOTO_STARTED"
    private static let VIDEO_STARTED = "CAPTURE_VIDEO_STARTED"
    private static let ROBUSTA_CAPTURE = "action.robusta.capture"
    private static let AGENTIC_START_RECORDING = "com.meta.smartglass.app.intent.action.AGENTIC_START_RECORDING"
    private static let CLOSE_APP_CAPTURE = "com.meta.smartglass.app.intent.action.CLOSE_APP_CAPTURE"
    private static let LAUNCH_TYPE = "com.meta.smartglass.intent.action.LAUNCH_TYPE"
    private static let REFERRER = "android.intent.extra.REFERRER_NAME"
    private static let IS_MODAL = "IS_MODAL"
    private static let CAPTURE_TYPE = "capture_type"

    public init(connection: GlassesConnection) {
        self.connection = connection
    }

    public func photo() async -> Bool {
        await ask("photo", done: { $0 == Self.PHOTO_STARTED }) {
            self.snIntent(
                Self.ROBUSTA_CAPTURE,
                self.text(Self.LAUNCH_TYPE, "CAPTURE_EXTRA_LAUNCH_TYPE_PHOTO"),
                self.text(Self.REFERRER, "SHORT_BUTTON"),
                self.flag(Self.IS_MODAL, true)
            )
        }
    }

    public func video(_ kind: VideoKind = .video) async -> Bool {
        await ask(kind.rawValue, done: { $0 == Self.VIDEO_STARTED }) {
            self.snIntent(Self.AGENTIC_START_RECORDING, self.text(Self.CAPTURE_TYPE, kind.rawValue))
        }
    }

    public func stop() async -> Bool {
        if connection.state.device?.camera != Self.VIDEO_STARTED { return true }
        return await ask("stop", done: { $0 != Self.VIDEO_STARTED }) {
            self.snIntent(Self.CLOSE_APP_CAPTURE)
        }
    }

    public func toggle(_ kind: VideoKind = .video) async -> Bool {
        connection.state.device?.camera == Self.VIDEO_STARTED ? await stop() : await video(kind)
    }

    private func ask(_ what: String, done: @escaping @Sendable (String?) -> Bool, intent: @escaping @Sendable () -> Data) async -> Bool {
        if connection.state.link != .ready {
            notesBroadcast.send("\(what): not connected")
            return false
        }
        let stream = connection.stateStream()
        let answered: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var skippedFirst = false
                for await st in stream {
                    if !skippedFirst {
                        skippedFirst = true
                        continue
                    }
                    let cam = st.device?.camera
                    if done(cam) { return cam ?? "" }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: Self.ANSWER_MS * 1_000_000)
                return nil
            }
            connection.submit { conn in
                try await conn.sendOnService(Self.SVC_COMPANION, messageType: Self.MT_SNINTENT, payload: intent())
            }
            let res = await group.next() ?? nil
            group.cancelAll()
            return res
        }
        notesBroadcast.send(answered != nil ? "\(what): \(answered!)" : "\(what): no answer from the glasses")
        return answered != nil
    }

    private func snIntent(_ action: String, _ extras: Data...) -> Data {
        var out = Wire.fieldBytes(1, Data(action.utf8))
        for e in extras { out += Wire.fieldBytes(2, e) }
        return out
    }

    private func text(_ key: String, _ value: String) -> Data {
        Wire.fieldBytes(1, Data(key.utf8)) + Wire.fieldBytes(5, Data(value.utf8))
    }

    private func flag(_ key: String, _ value: Bool) -> Data {
        Wire.fieldBytes(1, Data(key.utf8)) + Wire.fieldVarint(2, value ? 1 : 0)
    }
}
