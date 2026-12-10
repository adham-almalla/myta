import Foundation

/// One live session, as the layer above it needs to see one.
public protocol SessionHost: AnyObject, Sendable {
    var events: AsyncStream<SessionEvent> { get }
    var trustComplete: Bool { get }
    var credentialReceived: Bool { get }
    func start()
    func stop() async
    func submit(_ work: @escaping @Sendable (DataXConnection) async throws -> Void)
}

/// Builds one `SessionHost` per connection.
public protocol SessionHostFactory: Sendable {
    func create(target: GlassesTarget, bundle: IdentityBundle?) -> SessionHost
}
