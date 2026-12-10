import Engine
import Foundation
import NetworkExtension

/// Joins and removes the glasses' soft AP hotspot using `NEHotspotConfigurationManager`.
public final class HotspotManager: HotspotJoining, @unchecked Sendable {
    public init() {}

    public func join(ssid: String, password: String) async throws {
        let config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = true
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let error {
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
