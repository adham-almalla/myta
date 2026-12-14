import AccessorySetupKit
import Engine
import Foundation
import NetworkExtension
import SwiftUI
import UIKit

/// Joins the glasses' own Wi-Fi for an import.
///
/// The glasses are set up once as a Wi-Fi accessory with Apple's AccessorySetupKit (one system sheet, the first time).
/// After that iOS lets Myta join their network with no "wants to join Wi-Fi" question, the way first-party
/// accessory apps do. If that isn't available, it falls back to the regular join, which iOS asks about each time.
public final class HotspotManager: HotspotJoining, @unchecked Sendable {
    public init() {}

    public func join(ssid: String, password: String) async throws {
        if #available(iOS 18.0, *), let accessory = await GlassesAccessory.shared.accessory(ssid: ssid) {
            do {
                try await NEHotspotConfigurationManager.shared.joinAccessoryHotspot(accessory, passphrase: password)
                return
            } catch {
                if (error as NSError).code == NEHotspotConfigurationError.alreadyAssociated.rawValue { return }
                // Fall through to the regular join.
            }
        }
        let config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = false
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let error, (error as NSError).code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    public func forget(ssid: String) async {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }
}

/// The glasses as an AccessorySetupKit Wi-Fi accessory: added once through Apple's picker, remembered after.
@available(iOS 18.0, *)
@MainActor
final class GlassesAccessory {
    static let shared = GlassesAccessory()
    private let session = ASAccessorySession()
    private var active = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pick: CheckedContinuation<ASAccessory?, Never>?

    /// The accessory for this network, asking iOS to add it (one sheet) if it isn't known yet.
    func accessory(ssid: String) async -> ASAccessory? {
        await activate()
        if let known = session.accessories.first(where: { $0.ssid == ssid }) { return known }
        let descriptor = ASDiscoveryDescriptor()
        descriptor.ssid = ssid
        let item = ASPickerDisplayItem(name: "Your glasses", productImage: Self.image, descriptor: descriptor)
        return await withCheckedContinuation { cont in
            pick = cont
            session.showPicker(for: [item]) { [weak self] error in
                if error != nil { self?.finishPick(nil) }
            }
        }
    }

    private func activate() async {
        guard !active else { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
            if waiters.count > 1 { return }
            session.activate(on: .main) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }
        }
    }

    private func handle(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated:
            active = true
            waiters.forEach { $0.resume() }
            waiters = []
        case .accessoryAdded:
            finishPick(event.accessory)
        case .pickerDidDismiss:
            finishPick(nil)
        default:
            break
        }
    }

    private func finishPick(_ accessory: ASAccessory?) {
        pick?.resume(returning: accessory)
        pick = nil
    }

    /// The glasses mark, white on clear, for Apple's sheet.
    private static var image: UIImage {
        let renderer = ImageRenderer(content: GlassesMark().foregroundStyle(.white).frame(width: 240))
        renderer.scale = 3
        return renderer.uiImage ?? UIImage(systemName: "eyeglasses")!
    }
}
