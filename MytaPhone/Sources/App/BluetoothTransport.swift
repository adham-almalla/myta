import CoreBluetooth
import UIKit
import Engine
import Foundation

public let metaServiceUUID = CBUUID(string: "FD5F")
public let psmCharacteristicUUID = CBUUID(string: "05ACBE9F-6F61-4CA9-80BF-C8BBB52991C0")
public let metaCompanyId: UInt16 = 0x01AB
public let defaultL2capPsm: CBL2CAPPSM = 0x80

/// The PSM characteristic is 16-bit little-endian words; the channel's is the one in the LE dynamic range.
public func parsePsm(_ data: Data) -> CBL2CAPPSM? {
    let bytes = [UInt8](data)
    guard bytes.count >= 2 else { return nil }
    let words = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | (UInt16(bytes[$0 + 1]) << 8) }
    return words.first { (0x80...0xFF).contains($0) } ?? words.first { (0x01...0x7F).contains($0) }
}

/// Manufacturer data after the company id: legacy [product:2][flags], or V2 [version][product:2][reserved][flags].
public func parseAdvert(_ d: [UInt8]) -> (product: Int, pairing: Bool)? {
    guard d.count >= 3 else { return nil }
    if d[0] >= 0x80 { return (Int(d[1]) | Int(d[2]) << 8, d.count >= 5 && (d[4] & 1) != 0) }
    return (Int(d[0]) | Int(d[1]) << 8, (d[2] & 1) != 0)
}

/// Meta glasses (not a Neural Band) going by their advert, with the advert's pairing flag.
public func isMetaGlasses(_ ad: [String: Any]) -> (pairing: Bool, isGlasses: Bool) {
    let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
    var info: (product: Int, pairing: Bool)? = nil
    if let m = ad[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 2 {
        let b = [UInt8](m)
        if (UInt16(b[0]) | (UInt16(b[1]) << 8)) == metaCompanyId {
            info = parseAdvert(Array(b.dropFirst(2)))
        }
    }
    guard info != nil || services.contains(metaServiceUUID) else { return (false, false) }
    if info?.product == PRODUCT_ID_CERES { return (false, false) } // Meta Neural Band (1537)
    return (info?.pairing == true, true)
}

/// Scans for Meta glasses over Bluetooth LE and returns the first discovered peripheral UUID.
public final class BluetoothScanner: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private var central: CBCentralManager!
    private var continuation: CheckedContinuation<UUID?, Never>?
    private var timeoutTask: Task<Void, Never>?

    public func scanFirstGlasses(timeoutSeconds: TimeInterval = 15) async -> UUID? {
        await withCheckedContinuation { cont in
            self.continuation = cont
            DispatchQueue.main.async {
                self.central = CBCentralManager(delegate: self, queue: .main)
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    self?.finish(nil)
                }
            }
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            if central.state != .unknown && central.state != .resetting {
                finish(nil)
            }
            return
        }
        if let held = central.retrieveConnectedPeripherals(withServices: [metaServiceUUID]).first {
            finish(held.identifier)
            return
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard isMetaGlasses(advertisementData).isGlasses else { return }
        finish(peripheral.identifier)
    }

    private func finish(_ uuid: UUID?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        central?.stopScan()
        continuation?.resume(returning: uuid)
        continuation = nil
    }
}

/// CoreBluetooth L2CAP CoC transport for iOS, replacing TcpTransport + BluetoothBridge.
public final class BluetoothL2capTransport: NSObject, Transport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let targetUUID: UUID?
    private let onIdentifierResolved: @Sendable (UUID) -> Void
    private let meter: WireLog?

    private let lock = NSLock()
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var psm: CBL2CAPPSM?
    private var channelPipe: L2capStreamChannel?
    private var sduStream: SduStream?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var closed = false
    /// L2CAP opens and PSM reads tried on this connect; the glasses often refuse the first while the link encrypts.
    private var openTries = 0
    private var readTries = 0
    private var triedHeld = false

    public init(
        targetUUID: UUID?,
        meter: WireLog? = nil,
        onIdentifierResolved: @escaping @Sendable (UUID) -> Void = { _ in }
    ) {
        self.targetUUID = targetUUID
        self.meter = meter
        self.onIdentifierResolved = onIdentifierResolved
        super.init()
    }

    public func connect() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.withLock {
                self.closed = false
                self.connectContinuation = cont
                self.openTries = 0
                self.readTries = 0
                self.triedHeld = false
            }
            armTimeout()
            DispatchQueue.main.async {
                if self.central == nil {
                    self.central = CBCentralManager(delegate: self, queue: .main)
                } else {
                    self.centralManagerDidUpdateState(self.central!)
                }
            }
        }
    }

    public func send(_ frame: Data) async throws {
        let stream = try lock.withLock { () -> SduStream in
            guard let s = sduStream else { throw TransportClosedException("not connected") }
            return s
        }
        try await stream.send(frame)
    }

    public func receive() async throws -> Data {
        let stream = try lock.withLock { () -> SduStream in
            guard let s = sduStream else { throw TransportClosedException("not connected") }
            return s
        }
        return try await stream.receive()
    }

    public func close() {
        let (pipe, cont, p, c) = lock.withLock {
            closed = true
            let pipe = channelPipe
            let cont = connectContinuation
            let p = peripheral
            let c = central
            channelPipe = nil
            sduStream = nil
            connectContinuation = nil
            return (pipe, cont, p, c)
        }
        pipe?.close()
        cont?.resume(throwing: TransportClosedException("link closed"))
        DispatchQueue.main.async {
            c?.stopScan()
            if let p { c?.cancelPeripheralConnection(p) }
        }
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !lock.withLock({ closed }) else { return }
        switch central.state {
        case .poweredOn:
            if let targetUUID, let p = central.retrievePeripherals(withIdentifiers: [targetUUID]).first {
                hold(p, central: central)
            } else if let held = central.retrieveConnectedPeripherals(withServices: [metaServiceUUID]).first {
                onIdentifierResolved(held.identifier)
                hold(held, central: central)
            } else {
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            }
        case .poweredOff:
            failConnect(TransportConnectException(.bluetoothOff, "Bluetooth is turned off"))
        case .unauthorized:
            failConnect(TransportConnectException(.permissionRefused, "Bluetooth permission was refused"))
        case .unsupported:
            failConnect(TransportConnectException(.bluetoothUnsupported, "Bluetooth is not supported on this device"))
        default:
            break
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let match = (targetUUID != nil && peripheral.identifier == targetUUID) || isMetaGlasses(advertisementData).isGlasses
        guard match else { return }
        central.stopScan()
        if peripheral.identifier != targetUUID {
            onIdentifierResolved(peripheral.identifier)
        }
        hold(peripheral, central: central)
    }

    private func hold(_ p: CBPeripheral, central: CBCentralManager) {
        lock.withLock { self.peripheral = p }
        p.delegate = self
        central.connect(p, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !lock.withLock({ closed }) else { return }
        peripheral.discoverServices([metaServiceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard !lock.withLock({ closed }) else { return }
        // The glasses forgot this phone: trying again never works until the phone forgets them too.
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            NotificationCenter.default.post(name: .glassesForgotPhone, object: nil)
            failConnect(TransportConnectException(.permissionRefused, FORGET_GLASSES))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.lock.withLock({ self.closed }) else { return }
            central.connect(peripheral, options: nil)
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let pipe = lock.withLock { () -> L2capStreamChannel? in
            let old = channelPipe
            channelPipe = nil
            sduStream = nil
            return old
        }
        pipe?.close()
        // Dropped while still connecting: connect again (CoreBluetooth's connect never times out).
        if pipe == nil, !lock.withLock({ closed }), lock.withLock({ connectContinuation != nil }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { central.connect(peripheral, options: nil) }
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == metaServiceUUID }) else {
            openChannel(psm: defaultL2capPsm, on: peripheral)
            return
        }
        peripheral.discoverCharacteristics([psmCharacteristicUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == psmCharacteristicUUID }) else {
            openChannel(psm: defaultL2capPsm, on: peripheral)
            return
        }
        peripheral.readValue(for: c)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // A read refused for encryption makes iOS pair; read again rather than guess the PSM.
        if error != nil, characteristic.value == nil, lock.withLock({ readTries += 1; return readTries <= 5 }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, !self.lock.withLock({ self.closed }), peripheral.state == .connected else { return }
                peripheral.readValue(for: characteristic)
            }
            return
        }
        let resolved = characteristic.value.flatMap(parsePsm) ?? defaultL2capPsm
        openChannel(psm: resolved, on: peripheral)
    }

    private func openChannel(psm: CBL2CAPPSM, on peripheral: CBPeripheral) {
        lock.withLock { self.psm = psm }
        peripheral.openL2CAPChannel(psm)
    }

    public func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel, error == nil else {
            guard !lock.withLock({ closed }) else { return }
            let tries = lock.withLock { () -> Int in openTries += 1; return openTries }
            if tries < 6, let psm = lock.withLock({ self.psm }) {
                // The glasses refuse a channel while the link is still pairing or encrypting; try again shortly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, !self.lock.withLock({ self.closed }), peripheral.state == .connected else { return }
                    peripheral.openL2CAPChannel(psm)
                }
                return
            }
            let code = (error as NSError?).map { " (\($0.domain) \($0.code))" } ?? ""
            failConnect(TransportConnectException(.noAnswer, "L2CAP open failed: \(error?.localizedDescription ?? "?")\(code)", cause: error))
            return
        }
        let pipe = L2capStreamChannel(channel: channel)
        let sdu = SduStream(channel: pipe, wireLog: meter)
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            self.channelPipe = pipe
            self.sduStream = sdu
            let c = self.connectContinuation
            self.connectContinuation = nil
            return c
        }
        pipe.open()
        cont?.resume()
    }

    /// 45 seconds to reach the glasses while on screen; in the background keep waiting, since a pending connect
    /// costs nothing and wakes the app when the glasses show up.
    private func armTimeout() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.lock.withLock({ self.connectContinuation != nil }) else { return }
            if UIApplication.shared.applicationState == .active {
                self.failConnect(TransportConnectException(.noAnswer, "Couldn't reach the glasses within 45 seconds"))
            } else {
                self.armTimeout()
            }
        }
    }

    private func failConnect(_ error: Error) {
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = connectContinuation
            connectContinuation = nil
            return c
        }
        cont?.resume(throwing: error)
    }
}

/// Bridges `CBL2CAPChannel`'s `InputStream` and `OutputStream` to `AsyncByteChannel`.
private final class L2capStreamChannel: NSObject, AsyncByteChannel, StreamDelegate, @unchecked Sendable {
    private let channel: CBL2CAPChannel
    private let lock = NSLock()
    private var rxBuffer = Data()
    private var readWaiters: [(Int, CheckedContinuation<Data, Error>)] = []
    private var writeQueue: [(Data, Int, CheckedContinuation<Void, Error>)] = []
    private var streamError: Error?
    private var isClosed = false

    init(channel: CBL2CAPChannel) {
        self.channel = channel
        super.init()
    }

    func open() {
        DispatchQueue.main.async {
            for s in [self.channel.inputStream as Stream, self.channel.outputStream as Stream] {
                s.delegate = self
                s.schedule(in: .main, forMode: .default)
                s.open()
            }
        }
    }

    func readExactly(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if rxBuffer.count >= count {
                let out = Data(rxBuffer.prefix(count))
                rxBuffer.removeFirst(count)
                lock.unlock()
                cont.resume(returning: out)
                return
            }
            if isClosed {
                let err = streamError ?? TransportClosedException("L2CAP stream closed")
                lock.unlock()
                cont.resume(throwing: err)
                return
            }
            readWaiters.append((count, cont))
            lock.unlock()
        }
    }

    func writeAll(_ data: Data) async throws {
        if data.isEmpty { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if isClosed {
                let err = streamError ?? TransportClosedException("L2CAP stream closed")
                lock.unlock()
                cont.resume(throwing: err)
                return
            }
            writeQueue.append((data, 0, cont))
            lock.unlock()
            DispatchQueue.main.async { self.flushWrites() }
        }
    }

    func close() {
        let (rWaiters, wQueue) = lock.withLock { () -> ([(Int, CheckedContinuation<Data, Error>)], [(Data, Int, CheckedContinuation<Void, Error>)]) in
            isClosed = true
            let r = readWaiters
            let w = writeQueue
            readWaiters.removeAll()
            writeQueue.removeAll()
            return (r, w)
        }
        let err = TransportClosedException("L2CAP closed")
        rWaiters.forEach { $0.1.resume(throwing: err) }
        wQueue.forEach { $0.2.resume(throwing: err) }
        DispatchQueue.main.async {
            for s in [self.channel.inputStream as Stream, self.channel.outputStream as Stream] {
                s.close()
                s.remove(from: .main, forMode: .default)
            }
        }
    }

    private func flushWrites() {
        guard let out = channel.outputStream else { return }
        while out.hasSpaceAvailable {
            let item: (Data, Int, CheckedContinuation<Void, Error>)? = lock.withLock {
                writeQueue.isEmpty ? nil : writeQueue[0]
            }
            guard var current = item else { return }
            let remaining = current.0.count - current.1
            let written = current.0.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return out.write(base.advanced(by: current.1), maxLength: remaining)
            }
            if written > 0 {
                current.1 += written
                if current.1 >= current.0.count {
                    lock.withLock { _ = writeQueue.removeFirst() }
                    current.2.resume()
                } else {
                    lock.withLock { writeQueue[0] = current }
                }
            } else if written < 0 {
                close()
                return
            } else {
                return
            }
        }
    }

    private func readAvailable() {
        guard let input = channel.inputStream else { return }
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while input.hasBytesAvailable {
            let n = input.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            let chunk = Data(buf[0..<n])
            var fulfilled: [(CheckedContinuation<Data, Error>, Data)] = []
            lock.withLock {
                rxBuffer.append(chunk)
                while let first = readWaiters.first, rxBuffer.count >= first.0 {
                    let data = Data(rxBuffer.prefix(first.0))
                    rxBuffer.removeFirst(first.0)
                    readWaiters.removeFirst()
                    fulfilled.append((first.1, data))
                }
            }
            for (cont, data) in fulfilled {
                cont.resume(returning: data)
            }
        }
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasBytesAvailable:
            readAvailable()
        case .hasSpaceAvailable:
            flushWrites()
        case .errorOccurred, .endEncountered:
            close()
        default:
            break
        }
    }
}

/// The way out when the glasses dropped their pairing with this phone.
let FORGET_GLASSES = "In Settings, open Bluetooth, tap \u{24D8} next to your glasses, then Forget This Device. Then try again."

extension Notification.Name { static let glassesForgotPhone = Notification.Name("glassesForgotPhone") }
