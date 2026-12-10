import CryptoKit
import Foundation
import Security

/// Pure AES-256-GCM sealer with `VMS1` magic and AAD, matching `MacSealer` in `mac-glue/Mac.kt`.
public final class AesGcmSealer: Sealer, @unchecked Sendable {
    public static let MAGIC = Data("VMS1".utf8)
    private let keyProvider: @Sendable () throws -> SymmetricKey
    private let lock = NSLock()
    private var cachedKey: SymmetricKey?

    public init(keyProvider: @escaping @Sendable () throws -> SymmetricKey) {
        self.keyProvider = keyProvider
    }

    public convenience init(key: SymmetricKey) {
        self.init(keyProvider: { key })
    }

    private func loadKey() throws -> SymmetricKey {
        try lock.withLock {
            if let k = cachedKey { return k }
            let k = try keyProvider()
            cachedKey = k
            return k
        }
    }

    public func seal(_ data: Data) throws -> Data {
        let key = try loadKey()
        let nonce = AES.GCM.Nonce()
        let box = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: Self.MAGIC)
        guard let combined = box.combined else {
            throw SealingException("failed to combine sealed box")
        }
        return Self.MAGIC + combined
    }

    public func unseal(_ blob: Data) throws -> Data {
        guard blob.count >= Self.MAGIC.count + 12 + 16, blob.startsWithMagic(Self.MAGIC) else {
            throw SealingException("not a sealed bundle")
        }
        let key = try loadKey()
        let payload = blob.dropFirst(Self.MAGIC.count)
        do {
            let box = try AES.GCM.SealedBox(combined: payload)
            return try AES.GCM.open(box, using: key, authenticating: Self.MAGIC)
        } catch {
            throw SealingException("the store will not open: damaged, or its keychain item is gone", cause: error)
        }
    }
}

/// iOS Keychain-backed sealer replacing `MacSealer`.
public func makeKeychainSealer(service: String = "com.myta.ios", account: String = "store") -> Sealer {
    AesGcmSealer {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        let fresh = SymmetricKey(size: .bits256)
        let keyData = fresh.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ] as CFDictionary)
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SealingException("could not store the key in the keychain (status \(addStatus))")
        }
        return fresh
    }
}
