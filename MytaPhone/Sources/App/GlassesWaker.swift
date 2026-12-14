import BackgroundTasks
import CoreBluetooth
import Engine
import UIKit

/// Keeps a standing Bluetooth connect request on the glasses, under a restore identifier, so iOS wakes Myta (or
/// relaunches it after it was closed to save memory) whenever the glasses come in range. That is what lets the AI bot
/// button work for days without opening the app. Only a swipe-away in the app switcher stops this, until the next open.
@MainActor
final class GlassesWaker: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = GlassesWaker()
    static let restoreId = "myta.glasses.wake"
    static let refreshTask = "myta.outbox.refresh"

    private var central: CBCentralManager?
    private var held: CBPeripheral?
    /// Called when the glasses connect at the system level: open Myta's own link and register the button.
    var onGlasses: (() -> Void)?

    /// Call early in launch, or iOS won't hand the restored connection back.
    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreId,
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    /// Ask again for the glasses saved now (after setup, or when the AI bot gets turned on).
    func refresh() {
        guard let central, central.state == .poweredOn else { return }
        holdKnownGlasses(central)
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        MainActor.assumeIsolated {
            if let p = restored.first { held = p }
            assistantLog("Woken by the glasses")
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard central.state == .poweredOn else { return }
            holdKnownGlasses(central)
            if let p = held, p.state == .connected { onGlasses?(); listen(p) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { onGlasses?(); listen(peripheral) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        // Leave a fresh request standing: CoreBluetooth's connect never times out and wakes us when it lands.
        MainActor.assumeIsolated { central.connect(peripheral, options: nil) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { central.connect(peripheral, options: nil) }
    }

    private func holdKnownGlasses(_ central: CBCentralManager) {
        guard GrokBot.shared.enabled,
              let address = (try? MytaModel.shared.store.load())?.glassesAddress,
              let id = UUID(uuidString: address),
              let p = held?.identifier == id ? held : central.retrievePeripherals(withIdentifiers: [id]).first
        else { return }
        held = p
        if p.state != .connected && p.state != .connecting { central.connect(p, options: nil) }
    }

    // MARK: The glasses' wake signal. Before sending over Myta's link they send a one-byte Bluetooth notification;
    // iOS wakes Myta for that (not for the link's own data), so a press reaches a running Myta. It also tells us the
    // glasses want us: if Myta's link is down, bring it back so the button gets an answer.

    private var lastSignalLog = Date.distantPast

    private func listen(_ p: CBPeripheral) {
        p.delegate = self
        p.discoverServices(nil)
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] where c.properties.contains(.notify) || c.properties.contains(.indicate) {
                if !c.isNotifying { peripheral.setNotifyValue(true, for: c) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error { assistantLog("Can't hear the glasses' wake signal: \(error.localizedDescription)") }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard GrokBot.shared.enabled else { return }
            if UIApplication.shared.applicationState == .background, Date().timeIntervalSince(lastSignalLog) > 10 {
                lastSignalLog = Date()
                assistantLog("Wake signal from the glasses")
            }
            onGlasses?()
        }
    }

    // MARK: Background refresh: send saved notes even if the app isn't opened.

    static func registerRefresh() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTask, using: nil) { task in
            // Schedule the next one first: if this run is killed, the chain still goes on.
            scheduleRefresh()
            let run = Task {
                await Outbox.shared.flush()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { run.cancel() }
        }
    }

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

final class MytaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        GlassesWaker.registerRefresh()
        let woken = launchOptions?[.bluetoothCentrals] != nil
        assistantLog(application.applicationState == .background ? (woken ? "Myta started in the background by Bluetooth" : "Myta started in the background") : "Myta opened")
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            assistantLog("Phone is low on memory")
        }
        _ = PhoneHearing.shared // loads the phone model now if Myta was opened
        _ = PhoneCalls.shared // handles a tap on a call notification, even one that launched Myta
        let model = MytaModel.shared
        GlassesWaker.shared.onGlasses = { [weak model] in model?.glassesNearby() }
        GlassesWaker.shared.start()
        GlassesWaker.scheduleRefresh()
        return true
    }
}
