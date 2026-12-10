import Foundation

/// svc28 (smartglasses_appmanager) device state: the full snapshot and every push after it.
public let SVC_STATUS: Int = 28
public let MT_INIT: Int = 1000
public let MT_INIT_RESPONSE: Int = 1001
public let MT_DEVICE_STATE: Int = 2005
public let SUBSCRIPTION_DEVICE_STATE: Int64 = 1

public let DEVICE_STATE_TYPES: [Int: String] = [
    2005: "device_state", 2006: "device_state_update", 2007: "battery",
    2008: "case_battery", 2009: "camera", 2010: "capture_button", 2011: "captouch",
    2012: "hinge", 2013: "hardware", 2014: "led", 2015: "mount", 2016: "power",
    2017: "storage", 2018: "tampering", 2019: "thermal", 2020: "verified_session",
    2021: "peak_power", 2022: "audio_active", 2023: "streaming_active",
    2024: "hot_car", 2025: "bluetooth", 2026: "app_interrupt",
    2027: "storage_details", 2028: "device_lock", 2029: "registered_apps",
    2030: "emg_battery", 2031: "emg_band_tightness", 2032: "volume", 2033: "apps",
    2034: "call", 2035: "action_button", 2036: "emg_band_tightness_state",
    2037: "assistant_attention", 2039: "peak_power_throttling",
    2040: "emg_band_orientation", 2041: "water_detect", 2042: "camera_sensing",
    2043: "odc", 2044: "verified_session_info",
]

public let CHARGE_STATE: [Int64: String] = [
    0: "NO_DATA", 1: "CHARGING", 2: "CHARGING_FULL", 3: "CHARGING_LOW", 4: "NOT_CHARGING",
]
private let CHARGING_STATES: Set<String> = ["CHARGING", "CHARGING_FULL", "CHARGING_LOW"]
public let BATTERY_HEALTH: [Int64: String] = [
    0: "UNKNOWN", 1: "NORMAL", 2: "WARNING", 3: "CRITICAL", 4: "SHUTDOWN", 5: "EMERGENCY_SHUTDOWN",
]
public let MOUNT_STATE: [Int64: String] = [0: "NONE", 1: "DON", 2: "DOFF"]
public let CAMERA_STATE: [Int64: String] = [
    0: "NO_STATE", 1: "CAPTURE_PHOTO_STARTED", 2: "CAPTURE_VIDEO_STARTED",
    3: "CAPTURE_COMPLETED", 4: "CAPTURE_FAILED", 5: "CAPTURE_READY", 6: "CAMERA_FAILING",
    7: "CAPTURE_PREVIEW_STARTED", 8: "CAPTURE_PREVIEW_PHOTO_STARTED",
    9: "CAPTURE_PREVIEW_VIDEO_STARTED", 10: "CAPTURE_READY_PREVIEW_ON",
]
public let CAPTURE_BUTTON: [Int64: String] = [
    0: "UNKNOWN", 1: "SHORT_PRESS_DOWN", 2: "LONG_PRESS", 3: "VERY_LONG_PRESS",
    4: "VERY_VERY_LONG_PRESS", 5: "SHORT_PRESS_UP", 6: "EXTREMELY_LONG_PRESS",
    7: "VERY_VERY_LONG_PRESS_UP", 8: "DOUBLE_PRESS",
]
public let CAPTOUCH: [Int64: String] = [
    0: "UNKNOWN", 1: "SINGLE_TAP", 2: "DOUBLE_TAP", 3: "TAP_HOLD", 4: "SWIPE_BACKWARD",
    5: "SWIPE_FORWARD", 6: "SLIDE_BACKWARD", 7: "SLIDE_FORWARD", 8: "TRIPLE_TAP",
    9: "PRESENSE_TOUCHED", 10: "PRESENSE_CLEAR", 11: "PALM_TAP", 12: "PALM_HOLD",
]
public let ACTION_BUTTON: [Int64: String] = [
    0: "UNKNOWN", 1: "SHORT_PRESS_DOWN", 2: "SHORT_PRESS_UP", 3: "LONG_PRESS_UP",
]
public let HINGE: [Int64: String] = [0: "UNKNOWN", 1: "OPEN", 2: "CLOSED"]
public let STORAGE_LEVEL: [Int64: String] = [0: "UNDEFINED", 1: "STABLE", 2: "LOW", 3: "ZERO"]
public let LOCK_STATE: [Int64: String] = [0: "NO_LOCK", 1: "LOCKED", 2: "UNLOCKED"]
public let THERMAL_HEALTH: [Int64: String] = [
    0: "UNKNOWN", 1: "NORMAL", 2: "LIGHT", 3: "MODERATE", 4: "SEVERE", 5: "CRITICAL", 6: "SHUTDOWN",
]
public let VOLUME_STREAM: [Int64: String] = [0: "UNKNOWN", 1: "MEDIA", 2: "TELEPHONY", 3: "CURRENT"]
public let ASSISTANT_ATTENTION: [Int64: String] = [
    0: "UNKNOWN", 1: "IDLE", 2: "WAKE", 3: "LISTENING", 4: "PROCESSING", 5: "RESPONDING",
    6: "LONG_RUNNING_SESSION_ACTIVATED",
]
public let PEAK_POWER: [Int64: String] = [
    0: "UNKNOWN", 1: "NORMAL", 2: "THROTTLE_LEVEL_1", 3: "THROTTLE_LEVEL_2",
    4: "THROTTLE_LEVEL_3", 5: "SHUTDOWN",
]
public let ANCS_STATE: [Int64: String] = [
    0: "UNKNOWN", 1: "READY_TO_CONNECT", 2: "CONNECTING", 3: "CONNECTED", 4: "DISCONNECTED",
]
public let BTC_STATE: [Int64: String] = [0: "UNKNOWN", 1: "CONNECTED", 2: "DISCONNECTED"]
public let CALL_STATE: [Int64: String] = [
    0: "UNKNOWN", 1: "TERMINATED", 2: "DIALING", 3: "ACTIVE", 4: "INCOMING", 5: "WAITING",
    6: "ALERTING", 7: "HELD", 8: "HELD_BY_RESPONSE_AND_HOLD",
]
public let CALLING_STATE: [Int64: String] = [
    0: "UNKNOWN", 1: "IDLE", 2: "ACTIVE", 3: "RINGING", 4: "VIDEO_ACTIVE", 5: "PTT_ACTIVE",
    6: "DIALING", 7: "ACTIVE_3P",
]
public let CALL_PLATFORM: [Int64: String] = [
    0: "UNKNOWN", 1: "NATIVE", 2: "MESSENGER", 3: "INSTAGRAM", 4: "WHATSAPP",
]
public let APP_STATE: [Int64: String] = [0: "UNKNOWN", 1: "ACTIVE", 2: "INACTIVE", 3: "PAUSED"]
public let WATER_DETECT: [Int64: String] = [0: "UNKNOWN", 1: "DETECTED", 2: "NOT_DETECTED"]
public let CAMERA_SENSING: [Int64: String] = [
    0: "UNKNOWN", 1: "OFF", 2: "SENSING", 3: "PAUSED", 4: "UNMOUNTED", 5: "BUSY", 6: "ACS_ERROR",
]
public let ODC_STATE: [Int64: String] = [
    0: "UNKNOWN", 1: "STARTING", 2: "STARTED", 3: "STOPPING", 4: "STOPPED", 5: "FAILED",
]
public let CASE_PLATFORM: [Int64: String] = [
    0: "UNKNOWN", 1: "CABO", 2: "LYNX", 3: "BORA", 4: "RIO", 5: "BORACAY", 6: "BATAN",
    7: "ORCA", 8: "TIGERFISH", 9: "BRANZINO", 10: "BORA_ULC", 11: "ORCA_ULC", 16: "SHALE",
    17: "FUJI", 18: "RAPTOR", 19: "TOPAZ", 20: "BLUEFIN", 21: "BIGEYE", 253: "COCOS",
]

private func name(_ table: [Int64: String], _ value: Int64) -> String {
    table[value] ?? "UNKNOWN_\(value)"
}

public struct DeviceStatus: Equatable, Sendable {
    public let batteryPercent: Int64
    public let charging: Bool
    public let volts: Double
    public let temperatureC: Double
    public let worn: Bool
    public let storageFreeMb: Int64
    public let storageTotalMb: Int64
}

public struct Battery: Equatable, Sendable {
    public let percent: Int64
    public let charging: Bool
    public let chargeState: String
    public let health: String
    public let volts: Double
    public let temperatureC: Double
}

public struct CaseBattery: Equatable, Sendable {
    public let known: Bool
    public let present: Bool
    public let level: Int32
    public let scale: Int64
    public let percent: Int?
    public let charging: Bool
    public let health: String
    public let serial: String?
    public let firmware: String?
    public let platform: String
    public let incompatibleCharger: Bool
    public let liquidDetected: Bool
}

public struct Hardware: Equatable, Sendable {
    public let dspOk: Bool
    public let imuOk: Bool
    public let mcuOk: Bool
    public let microphoneOk: Bool
    public let speakerOk: Bool
    public let captouchOk: Bool
}

public struct Led: Equatable, Sendable {
    public let ledOk: Bool
    public let privacyLedOk: Bool
    public let ledActive: Bool
    public let privacyLedActive: Bool
}

public struct Tampering: Equatable, Sendable {
    public let tampered: Bool
    public let lux: Int64
    public let indoor: Bool
}

public struct Thermal: Equatable, Sendable {
    public let health: String
    public let temperature: Int64
    public let throttling: Bool
    public let throttleReason: Int64
}

public struct Bluetooth: Equatable, Sendable {
    public let ancs: String
    public let map: String
    public let pbap: String
    public let btc: String
}

public struct Storage: Equatable, Sendable {
    public let freeMb: Int64
    public let totalMb: Int64
}

public struct Volume: Equatable, Sendable {
    public let level: Int64
    public let percent: Int64
    public let stream: String
}

public struct Call: Equatable, Sendable {
    public let state: String
    public let callingState: String
    public let platform: String
    public let startTimeMs: Int64
}

public struct DeviceState: Equatable, Sendable {
    public var battery: Battery?
    public var `case`: CaseBattery?
    public var camera: String?
    public var captureButton: String?
    public var captouch: String?
    public var hinge: String?
    public var hardware: Hardware?
    public var led: Led?
    public var mount: String?
    public var deepSleepPending: Bool?
    public var inDeepSleep: Bool?
    public var storageLevel: String?
    public var tampering: Tampering?
    public var thermal: Thermal?
    public var sessionVerified: Bool?
    public var peakPower: [(Int64, String)]?
    public var audioActive: Bool?
    public var streamingActive: Bool?
    public var hotCar: Bool?
    public var bluetooth: Bluetooth?
    public var interruptedApp: Int64?
    public var storage: Storage?
    public var registeredApps: [Int64]?
    public var volume: Volume?
    public var lockState: String?
    public var apps: [(Int64, String)]?
    public var call: Call?
    public var actionButton: String?
    public var assistantAttention: String?
    public var waterDetect: String?
    public var cameraSensing: String?
    public var odc: String?
    public var overhead: Bool?
    public var interactionKey: String?

    public var worn: Bool? { mount.map { $0 == "DON" } }

    public static func == (lhs: DeviceState, rhs: DeviceState) -> Bool {
        lhs.battery == rhs.battery &&
            lhs.case == rhs.case &&
            lhs.camera == rhs.camera &&
            lhs.captureButton == rhs.captureButton &&
            lhs.captouch == rhs.captouch &&
            lhs.hinge == rhs.hinge &&
            lhs.hardware == rhs.hardware &&
            lhs.led == rhs.led &&
            lhs.mount == rhs.mount &&
            lhs.deepSleepPending == rhs.deepSleepPending &&
            lhs.inDeepSleep == rhs.inDeepSleep &&
            lhs.storageLevel == rhs.storageLevel &&
            lhs.tampering == rhs.tampering &&
            lhs.thermal == rhs.thermal &&
            lhs.sessionVerified == rhs.sessionVerified &&
            lhs.audioActive == rhs.audioActive &&
            lhs.streamingActive == rhs.streamingActive &&
            lhs.hotCar == rhs.hotCar &&
            lhs.bluetooth == rhs.bluetooth &&
            lhs.interruptedApp == rhs.interruptedApp &&
            lhs.storage == rhs.storage &&
            lhs.registeredApps == rhs.registeredApps &&
            lhs.volume == rhs.volume &&
            lhs.lockState == rhs.lockState &&
            lhs.call == rhs.call &&
            lhs.actionButton == rhs.actionButton &&
            lhs.assistantAttention == rhs.assistantAttention &&
            lhs.waterDetect == rhs.waterDetect &&
            lhs.cameraSensing == rhs.cameraSensing &&
            lhs.odc == rhs.odc &&
            lhs.overhead == rhs.overhead &&
            lhs.interactionKey == rhs.interactionKey
    }
}

public struct DeviceStateUpdate: Sendable {
    public let messageType: Int
    public let kind: String
    public let state: DeviceState

    public var status: DeviceStatus? {
        guard let battery = state.battery, let storage = state.storage, let mount = state.mount else { return nil }
        return DeviceStatus(
            batteryPercent: battery.percent,
            charging: battery.charging,
            volts: battery.volts,
            temperatureC: battery.temperatureC,
            worn: mount == "DON",
            storageFreeMb: storage.freeMb,
            storageTotalMb: storage.totalMb
        )
    }
}

public func mergeDeviceState(_ base: DeviceState, _ update: DeviceState) -> DeviceState {
    var out = base
    if let v = update.battery { out.battery = v }
    if let v = update.case { out.case = v }
    if let v = update.camera { out.camera = v }
    if let v = update.captureButton { out.captureButton = v }
    if let v = update.captouch { out.captouch = v }
    if let v = update.hinge { out.hinge = v }
    if let v = update.hardware { out.hardware = v }
    if let v = update.led { out.led = v }
    if let v = update.mount { out.mount = v }
    if let v = update.deepSleepPending { out.deepSleepPending = v }
    if let v = update.inDeepSleep { out.inDeepSleep = v }
    if let v = update.storageLevel { out.storageLevel = v }
    if let v = update.tampering { out.tampering = v }
    if let v = update.thermal { out.thermal = v }
    if let v = update.sessionVerified { out.sessionVerified = v }
    if let v = update.peakPower { out.peakPower = v }
    if let v = update.audioActive { out.audioActive = v }
    if let v = update.streamingActive { out.streamingActive = v }
    if let v = update.hotCar { out.hotCar = v }
    if let v = update.bluetooth { out.bluetooth = v }
    if let v = update.interruptedApp { out.interruptedApp = v }
    if let v = update.storage { out.storage = v }
    if let v = update.registeredApps { out.registeredApps = v }
    if let v = update.volume { out.volume = v }
    if let v = update.lockState { out.lockState = v }
    if let v = update.apps { out.apps = v }
    if let v = update.call { out.call = v }
    if let v = update.actionButton { out.actionButton = v }
    if let v = update.assistantAttention { out.assistantAttention = v }
    if let v = update.waterDetect { out.waterDetect = v }
    if let v = update.cameraSensing { out.cameraSensing = v }
    if let v = update.odc { out.odc = v }
    if let v = update.overhead { out.overhead = v }
    if let v = update.interactionKey { out.interactionKey = v }
    return out
}

public func isDeviceStateType(_ messageType: Int) -> Bool {
    DEVICE_STATE_TYPES[messageType] != nil
}

public func decodeDeviceState(_ payload: Data) throws -> DeviceStatus {
    let top = try Wire.parse(payload)
    let battery = try Wire.parse(top.bytes(1))
    let storage = try Wire.parse(top.bytes(21))
    let charge = CHARGE_STATE[battery.varint(2)] ?? ""
    let wornState = MOUNT_STATE[top.varint(9)] ?? ""
    return DeviceStatus(
        batteryPercent: battery.varint(3),
        charging: CHARGING_STATES.contains(charge),
        volts: Double(battery.varint(5)) / 1000.0,
        temperatureC: Double(battery.varint(4)) / 1000.0,
        worn: wornState == "DON",
        storageFreeMb: storage.varint(1),
        storageTotalMb: storage.varint(2)
    )
}

public func decodeDeviceStateUpdate(messageType: Int, payload: Data) throws -> DeviceStateUpdate {
    let kind = DEVICE_STATE_TYPES[messageType] ?? "unknown_\(messageType)"
    return DeviceStateUpdate(messageType: messageType, kind: kind, state: try decodeDeviceStateFull(payload))
}

private func text(_ fields: Wire.Fields, _ number: Int) -> String {
    String(decoding: fields.bytes(number), as: UTF8.self)
}

private func int32(_ value: Int64) -> Int32 {
    Int32(truncatingIfNeeded: value)
}

private func bool(_ value: Int64) -> Bool {
    value != 0
}

private func decodeCase(_ c: Wire.Fields) -> CaseBattery {
    let level = int32(c.varint(3))
    let rawScale = c.varint(7)
    let scale: Int64 = rawScale != 0 ? rawScale : 4
    let known = (0...scale).contains(Int64(level))
    let firmware = text(c, 5)
    let serial = text(c, 4)
    return CaseBattery(
        known: known,
        present: bool(c.varint(8)),
        level: level,
        scale: scale,
        percent: (known && scale == 100) ? Int(level) : nil,
        charging: bool(c.varint(2)),
        health: name(BATTERY_HEALTH, c.varint(1)),
        serial: serial.isEmpty ? nil : serial,
        firmware: (firmware.isEmpty || firmware == "0.0.0") ? nil : firmware,
        platform: name(CASE_PLATFORM, c.varint(9)),
        incompatibleCharger: bool(c.varint(6)),
        liquidDetected: bool(c.varint(10))
    )
}

public func decodeDeviceStateFull(_ payload: Data) throws -> DeviceState {
    let top = try Wire.parse(payload)
    var state = DeviceState()

    if top.has(1) {
        let b = try Wire.parse(top.bytes(1))
        let charge = name(CHARGE_STATE, b.varint(2))
        state.battery = Battery(
            percent: b.varint(3),
            charging: CHARGING_STATES.contains(charge),
            chargeState: charge,
            health: name(BATTERY_HEALTH, b.varint(1)),
            volts: Double(b.varint(5)) / 1000.0,
            temperatureC: Double(b.varint(4)) / 1000.0
        )
    }
    if top.has(2) { state.case = decodeCase(try Wire.parse(top.bytes(2))) }
    if top.has(3) { state.camera = name(CAMERA_STATE, top.varint(3)) }
    if top.has(4) { state.captureButton = name(CAPTURE_BUTTON, top.varint(4)) }
    if top.has(5) { state.captouch = name(CAPTOUCH, top.varint(5)) }
    if top.has(6) { state.hinge = name(HINGE, top.varint(6)) }
    if top.has(7) {
        let h = try Wire.parse(top.bytes(7))
        state.hardware = Hardware(
            dspOk: bool(h.varint(1)), imuOk: bool(h.varint(2)), mcuOk: bool(h.varint(3)),
            microphoneOk: bool(h.varint(4)), speakerOk: bool(h.varint(5)), captouchOk: bool(h.varint(6))
        )
    }
    if top.has(8) {
        let led = try Wire.parse(top.bytes(8))
        state.led = Led(
            ledOk: bool(led.varint(1)), privacyLedOk: bool(led.varint(2)),
            ledActive: bool(led.varint(3)), privacyLedActive: bool(led.varint(4))
        )
    }
    if top.has(9) { state.mount = name(MOUNT_STATE, top.varint(9)) }
    if top.has(10) {
        let p = try Wire.parse(top.bytes(10))
        state.deepSleepPending = bool(p.varint(1))
        state.inDeepSleep = bool(p.varint(2))
    }
    if top.has(11) { state.storageLevel = name(STORAGE_LEVEL, top.varint(11)) }
    if top.has(12) {
        let t = try Wire.parse(top.bytes(12))
        state.tampering = Tampering(tampered: bool(t.varint(1)), lux: t.varint(2), indoor: bool(t.varint(3)))
    }
    if top.has(13) {
        let t = try Wire.parse(top.bytes(13))
        state.thermal = Thermal(
            health: name(THERMAL_HEALTH, t.varint(1)), temperature: t.varint(2),
            throttling: bool(t.varint(3)), throttleReason: t.varint(4)
        )
    }
    if top.has(14) { state.sessionVerified = bool(top.varint(14)) }
    if top.has(15) {
        state.peakPower = try top.repeatedBytes(15).map { blob in
            let e = try Wire.parse(blob)
            return (e.varint(1), name(PEAK_POWER, e.varint(2)))
        }
    }
    if top.has(16) { state.audioActive = bool(top.varint(16)) }
    if top.has(17) { state.streamingActive = bool(top.varint(17)) }
    if top.has(18) { state.hotCar = bool(top.varint(18)) }
    if top.has(19) {
        let b = try Wire.parse(top.bytes(19))
        state.bluetooth = Bluetooth(
            ancs: name(ANCS_STATE, b.varint(1)), map: name(ANCS_STATE, b.varint(2)),
            pbap: name(ANCS_STATE, b.varint(3)), btc: name(BTC_STATE, b.varint(4))
        )
    }
    if top.has(20) { state.interruptedApp = try Wire.parse(top.bytes(20)).varint(1) }
    if top.has(21) {
        let s = try Wire.parse(top.bytes(21))
        state.storage = Storage(freeMb: s.varint(1), totalMb: s.varint(2))
    }
    if top.has(22) {
        state.registeredApps = try top.repeatedBytes(22).map { try Wire.parse($0).varint(1) }
    }
    if top.has(25) {
        let v = try Wire.parse(top.bytes(25))
        state.volume = Volume(level: v.varint(1), percent: v.varint(3), stream: name(VOLUME_STREAM, v.varint(2)))
    }
    if top.has(26) { state.lockState = name(LOCK_STATE, top.varint(26)) }
    if top.has(27) {
        state.apps = try top.repeatedBytes(27).map { blob in
            let e = try Wire.parse(blob)
            return (e.varint(1), name(APP_STATE, e.varint(2)))
        }
    }
    if top.has(28) {
        let c = try Wire.parse(top.bytes(28))
        state.call = Call(
            state: name(CALL_STATE, c.varint(1)), callingState: name(CALLING_STATE, c.varint(2)),
            platform: name(CALL_PLATFORM, c.varint(3)), startTimeMs: c.varint(4)
        )
    }
    if top.has(29) { state.actionButton = name(ACTION_BUTTON, top.varint(29)) }
    if top.has(31) {
        state.assistantAttention = name(ASSISTANT_ATTENTION, try Wire.parse(top.bytes(31)).varint(1))
    }
    if top.has(35) { state.waterDetect = name(WATER_DETECT, top.varint(35)) }
    if top.has(36) { state.cameraSensing = name(CAMERA_SENSING, top.varint(36)) }
    if top.has(37) { state.odc = name(ODC_STATE, top.varint(37)) }
    if top.has(39) { state.overhead = bool(top.varint(39)) }
    if top.has(10000) { state.interactionKey = text(top, 10000) }
    return state
}

/// Build a CompanionDeviceInit (message type 1000) that subscribes to DEVICE_STATE.
public func buildSubscribe(interactionKey: String? = nil) -> (Data, String) {
    let key = interactionKey ?? UUID().uuidString
    let subscription = Wire.fieldBytes(1, Wire.encodeVarint(SUBSCRIPTION_DEVICE_STATE))
    return (subscription + Wire.fieldBytes(2, Data(key.utf8)), key)
}

public func subscribeToDeviceStatus(_ connection: DataXConnection) async throws {
    _ = try await subscribeOn(connection, channel: nil)
}

@discardableResult
public func subscribeOn(_ connection: DataXConnection, channel: Int?) async throws -> Int {
    let (payload, _) = buildSubscribe()
    let on = channel ?? connection.openChannel(serviceId: SVC_STATUS)
    try await connection.send(on, payload: payload, messageType: MT_INIT, serviceId: SVC_STATUS)
    return on
}
