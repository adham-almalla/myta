import CryptoKit
import Foundation

/// The PEM is not a key, or not a key of the right kind.
public struct CredentialsException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let cause: Error?
    public var description: String { message }

    public init(_ message: String, cause: Error? = nil) {
        self.message = message
        self.cause = cause
    }
}

/// Where the client's identity comes from.
public protocol Credentials: Sendable {
    var appEcKey: P256.Signing.PrivateKey { get }
    /// The public key as 64 raw bytes, x concatenated with y.
    var appPublicKey: Data { get }
}

/// A `Credentials` backed by an `IdentityBundle`.
public final class BundleCredentials: Credentials, @unchecked Sendable, CustomStringConvertible {
    private let bundle: IdentityBundle
    private let lock = NSLock()
    private var cachedKey: P256.Signing.PrivateKey?

    public init(bundle: IdentityBundle) {
        self.bundle = bundle
    }

    public var appEcKey: P256.Signing.PrivateKey {
        lock.withLock {
            if let k = cachedKey { return k }
            let k = try! readPrivateKeyPem(bundle.privateKeyPem)
            cachedKey = k
            return k
        }
    }

    public var appPublicKey: Data {
        appEcKey.publicKey.rawRepresentation
    }

    public var description: String {
        "BundleCredentials(serial=\(bundle.serial))"
    }
}

/// The 64 raw bytes of a private key's public half.
func publicKeyOf(_ key: P256.Signing.PrivateKey) -> Data {
    key.publicKey.rawRepresentation
}

private let PKCS8_HEADER = "-----BEGIN PRIVATE KEY-----"
private let PKCS8_FOOTER = "-----END PRIVATE KEY-----"
private let SEC1_HEADER = "-----BEGIN EC PRIVATE KEY-----"
private let SEC1_FOOTER = "-----END EC PRIVATE KEY-----"
private let ENCRYPTED_HEADER = "-----BEGIN ENCRYPTED PRIVATE KEY-----"

/// Parse an unencrypted P-256 private key PEM (SEC1 or PKCS#8).
public func readPrivateKeyPem(_ pem: Data) throws -> P256.Signing.PrivateKey {
    guard let text = String(data: pem, encoding: .ascii) ?? String(data: pem, encoding: .utf8) else {
        throw CredentialsException("this is not a PEM private key")
    }
    if text.contains(ENCRYPTED_HEADER) {
        throw CredentialsException(
            "the owner key is encrypted. Export it without a passphrase and import it again."
        )
    }
    if text.contains(SEC1_HEADER) {
        let der = try derBody(text, header: SEC1_HEADER, footer: SEC1_FOOTER)
        let scalar = try sec1Scalar(der)
        do {
            return try P256.Signing.PrivateKey(rawRepresentation: scalar)
        } catch {
            throw CredentialsException("the owner key is not a P-256 key", cause: error)
        }
    }
    if text.contains(PKCS8_HEADER) {
        let der = try derBody(text, header: PKCS8_HEADER, footer: PKCS8_FOOTER)
        do {
            return try P256.Signing.PrivateKey(derRepresentation: der)
        } catch {
            throw CredentialsException("the owner key is not an elliptic curve key", cause: error)
        }
    }
    throw CredentialsException("this is not a PEM private key")
}

private func derBody(_ text: String, header: String, footer: String) throws -> Data {
    guard let startRange = text.range(of: header),
          let endRange = text.range(of: footer, range: startRange.upperBound..<text.endIndex) else {
        throw CredentialsException("this is not a PEM private key")
    }
    let body = String(text[startRange.upperBound..<endRange.lowerBound].filter { !$0.isWhitespace })
    guard let data = Data(base64Encoded: body) else {
        throw CredentialsException("this is not a PEM private key")
    }
    return data
}

/// The private scalar out of a SEC1 `ECPrivateKey`, RFC 5915 section 3.
func sec1Scalar(_ der: Data) throws -> Data {
    do {
        let sequence = DerReader(try DerReader(der).read(DerReader.SEQUENCE))
        _ = try sequence.read(DerReader.INTEGER) // version, always 1
        let scalar = try sequence.read(DerReader.OCTET_STRING)
        if scalar.count > 32 {
            throw CredentialsException("the owner key is not a P-256 key")
        }
        return Data(repeating: 0, count: 32 - scalar.count) + scalar
    } catch let err as CredentialsException {
        throw err
    } catch {
        throw CredentialsException("the owner key is not in the expected format", cause: error)
    }
}
