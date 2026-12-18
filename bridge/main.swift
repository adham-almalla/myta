// visor-bridge: the glasses' LE L2CAP channel as a localhost TCP socket, for the JVM side of Visor for Mac.
//
//   visor-bridge scan [seconds]          list Meta glasses nearby (and ones macOS already holds)
//   visor-bridge serve <uuid> [port]     hold that pair and pipe L2CAP <-> 127.0.0.1:port (default 47720)
//
// Each TCP client gets a fresh L2CAP channel, so the session's reconnect ladder works as on Android.

import CoreBluetooth
import Foundation
import Network

let metaService = CBUUID(string: "FD5F")
let psmCharacteristic = CBUUID(string: "05ACBE9F-6F61-4CA9-80BF-C8BBB52991C0")
let metaCompany: UInt16 = 0x01AB
let defaultPsm: CBL2CAPPSM = 0x80

func log(_ text: String) {
    FileHandle.standardError.write("[bridge] \(text)\n".data(using: .utf8)!)
}

/// The PSM characteristic is 16-bit little-endian words; the channel's is the one in the LE dynamic range.
func parsePsm(_ data: Data) -> CBL2CAPPSM? {
    let bytes = [UInt8](data)
    let words = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | (UInt16(bytes[$0 + 1]) << 8) }
    return words.first { (0x80...0xFF).contains($0) } ?? words.first { (0x01...0x7F).contains($0) }
}

/// Manufacturer data after the company id: legacy [product:2][flags], or V2 [version][product:2][reserved][flags].
func advert(_ d: [UInt8]) -> (product: Int, pairing: Bool)? {
    guard d.count >= 3 else { return nil }
    if d[0] >= 0x80 { return (Int(d[1]) | Int(d[2]) << 8, d.count >= 5 && d[4] & 1 != 0) }
    return (Int(d[0]) | Int(d[1]) << 8, d[2] & 1 != 0)
}

/// Meta glasses (not a Neural Band) going by their advert, with the advert's pairing flag.
func metaGlasses(_ ad: [String: Any]) -> (pairing: Bool, isGlasses: Bool) {
    let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
    var info: (product: Int, pairing: Bool)? = nil
    if let m = ad[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 2 {
        let b = [UInt8](m)
        if UInt16(b[0]) | UInt16(b[1]) << 8 == metaCompany { info = advert(Array(b.dropFirst(2))) }
    }
    guard info != nil || services.contains(metaService) else { return (false, false) }
    if info?.product == 1537 { return (false, false) } // Meta Neural Band
    return (info?.pairing == true, true)
}

final class Scanner: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager!
    private var seen = Set<UUID>()
    private let seconds: Double

    init(seconds: Double) {
        self.seconds = seconds
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        // Never hang on a permission prompt nobody answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 60) {
            log("Bluetooth never came on; allow visor-bridge in System Settings > Privacy & Security > Bluetooth")
            exit(1)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            if central.state == .unauthorized {
                log("Bluetooth permission refused: allow visor-bridge in System Settings > Privacy & Security > Bluetooth")
                exit(1)
            }
            if central.state != .unknown && central.state != .resetting { log("Bluetooth is not available (state \(central.state.rawValue))"); exit(1) }
            return
        }
        for p in central.retrieveConnectedPeripherals(withServices: [metaService]) {
            seen.insert(p.identifier)
            print("\(p.identifier)  \(p.name ?? "?")  held-by-macOS")
        }
        log("scanning for \(Int(seconds))s; put new glasses in pairing mode (fold, hold capture button ~5s)")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let meta = metaGlasses(ad)
        guard meta.isGlasses, seen.insert(p.identifier).inserted else { return }
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? "Meta glasses"
        print("\(p.identifier)  \(name)  rssi \(rssi)  pairing=\(meta.pairing ? "yes" : "no")")
    }
}

/// One TCP client and the L2CAP channel opened for it.
final class Pipe: NSObject, StreamDelegate {
    let tcp: NWConnection
    private var channel: CBL2CAPChannel?
    private var pending = Data()
    private var closed = false
    var onClose: (() -> Void)?

    init(tcp: NWConnection) {
        self.tcp = tcp
        super.init()
    }

    func start() {
        tcp.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close("tcp failed") }
            if case .cancelled = state { self?.close("tcp closed") }
        }
        tcp.start(queue: .main)
        receiveTcp()
    }

    func attach(_ channel: CBL2CAPChannel) {
        guard !closed else { return }
        self.channel = channel
        for s in [channel.inputStream as Stream, channel.outputStream as Stream] {
            s.delegate = self
            s.schedule(in: .main, forMode: .default)
            s.open()
        }
        log("L2CAP psm \(channel.psm) open")
        flush()
    }

    private func receiveTcp() {
        tcp.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.pending.append(data)
                self.flush()
            }
            if done || error != nil { self.close("tcp client went away"); return }
            self.receiveTcp()
        }
    }

    private func flush() {
        guard let out = channel?.outputStream, out.hasSpaceAvailable, !pending.isEmpty else { return }
        let written = pending.withUnsafeBytes { out.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: pending.count) }
        if written > 0 { pending.removeFirst(written) }
        if written < 0 { close("L2CAP write failed") }
    }

    func stream(_ s: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable:
            guard let input = s as? InputStream else { return }
            var buf = [UInt8](repeating: 0, count: 1 << 16)
            while input.hasBytesAvailable {
                let n = input.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                tcp.send(content: Data(buf[0..<n]), completion: .contentProcessed { _ in })
            }
        case .hasSpaceAvailable: flush()
        case .errorOccurred, .endEncountered: close("L2CAP closed")
        default: break
        }
    }

    func close(_ why: String) {
        guard !closed else { return }
        closed = true
        log(why)
        if let c = channel {
            for s in [c.inputStream as Stream, c.outputStream as Stream] { s.close(); s.remove(from: .main, forMode: .default) }
        }
        channel = nil
        tcp.cancel()
        onClose?()
    }
}

final class Server: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private let target: UUID
    private let port: UInt16
    private var peripheral: CBPeripheral?
    private var psm: CBL2CAPPSM?
    private var listener: NWListener?
    private var waiting: [Pipe] = []
    private var current: Pipe?
    /// When the LE link last came up, and recent drops: a link that keeps falling over is a failed pairing,
    /// and reconnecting at once would make macOS ask for a pairing code again and again.
    private var upAt: Date?
    private var quickDrops: [Date] = []

    init(target: UUID, port: UInt16) {
        self.target = target
        self.port = port
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        // Go away with the visor script that started us, even if it was killed before it could stop us.
        let parent = getppid()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in if getppid() != parent { exit(0) } }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
                log("Bluetooth is not available (state \(central.state.rawValue))")
            }
            return
        }
        listen()
        if let p = central.retrievePeripherals(withIdentifiers: [target]).first {
            hold(p)
        } else {
            log("not known yet, scanning for \(target)")
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    /// macOS sometimes forgets the glasses and gives them a new id; then take the first Meta glasses that show up.
    /// The visor script saves the new id, and the glasses' own owner check still guards the session.
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard p.identifier == target || metaGlasses(advertisementData).isGlasses else { return }
        if p.identifier != target { log("glasses now at \(p.identifier)") }
        central.stopScan()
        hold(p)
    }

    /// CoreBluetooth's connect never times out: like Android's auto-connect, it comes up whenever they are in reach.
    private func hold(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        log("holding \(p.name ?? "glasses") \(p.identifier)")
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        upAt = Date()
        log("LE link up")
        p.discoverServices([metaService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("connect failed: \(error?.localizedDescription ?? "?")")
        dropped(p, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log("LE link down: \(error?.localizedDescription ?? "no reason")")
        current?.close("LE link dropped")
        dropped(p, error)
    }

    /// Hold again, slower each time the link fails quickly; give up when the pairing is the problem.
    private func dropped(_ p: CBPeripheral, _ error: Error?) {
        let now = Date()
        if upAt.map({ now.timeIntervalSince($0) < 10 }) ?? true { quickDrops.append(now) }
        quickDrops.removeAll { now.timeIntervalSince($0) > 120 }
        upAt = nil
        if pairingFailed(error) || quickDrops.count >= 4 {
            central.cancelPeripheralConnection(p)
            log("pairing failed: the Mac and the glasses no longer trust each other. In System Settings > Bluetooth, forget Meta Glasses, then try again")
            exit(3)
        }
        let wait = min(30, pow(2, Double(quickDrops.count)))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, p.state == .disconnected else { return }
            self.central.connect(p, options: nil)
        }
    }

    private func pairingFailed(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        if error.domain == CBErrorDomain {
            return [CBError.peerRemovedPairingInformation.rawValue, CBError.encryptionTimedOut.rawValue].contains(error.code)
        }
        if error.domain == CBATTErrorDomain {
            return [CBATTError.insufficientAuthentication.rawValue, CBATTError.insufficientEncryption.rawValue].contains(error.code)
        }
        return false
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = p.services?.first(where: { $0.uuid == metaService }) else {
            log("no FD5F service (\(error?.localizedDescription ?? "not listed")); using psm 0x80")
            ready(defaultPsm)
            return
        }
        p.discoverCharacteristics([psmCharacteristic], for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == psmCharacteristic }) else {
            ready(defaultPsm)
            return
        }
        p.readValue(for: c)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let error { log("PSM read failed: \(error.localizedDescription)") }
        if pairingFailed(error) { dropped(p, error); return }
        ready(c.value.flatMap(parsePsm) ?? defaultPsm)
    }

    private func ready(_ psm: CBL2CAPPSM) {
        if self.psm == nil { log("ready: psm \(psm), clients on 127.0.0.1:\(port)") }
        self.psm = psm
        openNext()
    }

    private func listen() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            l.stateUpdateHandler = { state in if case .failed(let e) = state { log("listener failed: \(e)"); exit(1) } }
            l.start(queue: .main)
            listener = l
        } catch {
            log("cannot listen on \(port): \(error)")
            exit(1)
        }
    }

    private func accept(_ conn: NWConnection) {
        // One session at a time, as the glasses allow: a new client replaces the old one.
        current?.close("replaced by a new client")
        let pipe = Pipe(tcp: conn)
        pipe.onClose = { [weak self, weak pipe] in
            guard let self else { return }
            if self.current === pipe { self.current = nil }
            self.waiting.removeAll { $0 === pipe }
        }
        pipe.start()
        current = pipe
        waiting.append(pipe)
        log("client connected")
        openNext()
    }

    private func openNext() {
        guard let p = peripheral, p.state == .connected, let psm, !waiting.isEmpty else { return }
        p.openL2CAPChannel(psm)
    }

    func peripheral(_ p: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard !waiting.isEmpty else { return }
        let pipe = waiting.removeFirst()
        guard let channel, error == nil else {
            log("L2CAP open failed: \(error?.localizedDescription ?? "?")")
            pipe.close("no channel")
            return
        }
        pipe.attach(channel)
    }
}

/// macOS asks for Bluetooth on behalf of the app that launched us (Terminal, an IDE), and kills us if that app has no
/// Bluetooth usage string. Respawn disclaimed, so this binary is responsible for itself and its own Info.plist counts.
var child: pid_t = 0
func respawnDisclaimed() {
    if getenv("VISOR_BRIDGE_CHILD") != nil { return }
    typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return }
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    _ = unsafeBitCast(symbol, to: SetDisclaim.self)(&attr, 1)
    setenv("VISOR_BRIDGE_CHILD", "1", 1)
    let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
    var argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) } + [nil]
    guard posix_spawn(&child, path, nil, &attr, &argv, environ) == 0 else { return }
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig) { s in kill(child, s); exit(128 + s) }
    }
    var status: Int32 = 0
    waitpid(child, &status, 0)
    exit(status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f))
}
respawnDisclaimed()

let args = CommandLine.arguments
var keep: AnyObject?
switch args.count > 1 ? args[1] : "" {
case "scan":
    keep = Scanner(seconds: args.count > 2 ? Double(args[2]) ?? 15 : 15)
case "serve":
    guard args.count > 2, let id = UUID(uuidString: args[2]) else {
        log("usage: visor-bridge serve <uuid> [port]")
        exit(2)
    }
    keep = Server(target: id, port: args.count > 3 ? UInt16(args[3]) ?? 47720 : 47720)
default:
    log("usage: visor-bridge scan [seconds] | serve <uuid> [port]")
    exit(2)
}
RunLoop.main.run()
