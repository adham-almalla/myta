import Foundation

/// Where bundles live.
public final class IdentityStore: @unchecked Sendable {
    public static let STORE_FILE = "identities.sealed"

    private let directory: URL
    private let sealer: Sealer
    private let lock = NSLock()

    private var path: URL { directory.appendingPathComponent(Self.STORE_FILE) }

    public init(directory: URL, sealer: Sealer) {
        self.directory = directory
        self.sealer = sealer
    }

    public func all() throws -> [IdentityBundle] {
        try lock.withLock {
            try readAllLocked()
        }
    }

    private func readAllLocked() throws -> [IdentityBundle] {
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        let blob = try Data(contentsOf: path)
        let plain = try sealer.unseal(blob)
        let text = String(decoding: plain, as: UTF8.self)
        return try bundlesFromJson(text)
    }

    /// One bundle, by serial, or the only one there is.
    public func load(serial: String? = nil) throws -> IdentityBundle? {
        let bundles = try all()
        if let serial {
            return bundles.first { $0.serial == serial }
        }
        return bundles.count == 1 ? bundles[0] : nil
    }

    /// The one owner key this account uses, or nil before the first import.
    public func ownerKeyPem() throws -> Data? {
        try all().first?.privateKeyPem
    }

    /// True when the stored bundles do not all share one owner key.
    public func mixedKeys() throws -> Bool {
        Set(try all().map { $0.privateKeyPem }).count > 1
    }

    /// Add or replace by serial, then reseal the whole file.
    public func save(_ bundle: IdentityBundle) throws {
        try lock.withLock {
            let bundles = try readAllLocked().filter { $0.serial != bundle.serial } + [bundle]
            let payload = Data(try bundlesToJson(bundles).utf8)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try writeAtomicallyLocked(try sealer.seal(payload))
        }
    }

    /// Forget the glasses with `serial`: their bundle goes, the others stay.
    public func remove(serial: String) throws {
        try lock.withLock {
            let bundles = try readAllLocked().filter { $0.serial != serial }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let payload = Data(try bundlesToJson(bundles).utf8)
            try writeAtomicallyLocked(try sealer.seal(payload))
        }
    }

    private func writeAtomicallyLocked(_ blob: Data) throws {
        try blob.write(to: path, options: .atomic)
    }
}
