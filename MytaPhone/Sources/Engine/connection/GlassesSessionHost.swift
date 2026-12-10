import Foundation

/// The real session, behind the seam the connection is written against.
public final class GlassesSessionHost: SessionHost, @unchecked Sendable {
    private let session: GlassesSession

    public init(session: GlassesSession) {
        self.session = session
    }

    public var events: AsyncStream<SessionEvent> { session.events }
    public var trustComplete: Bool { session.trustResult?.complete == true }
    public var credentialReceived: Bool { session.trustResult?.rxOk == true }

    public func start() { session.start() }
    public func stop() async { await session.stop() }

    public func submit(_ work: @escaping @Sendable (DataXConnection) async throws -> Void) {
        session.submit { running in
            if let conn = running.connection {
                try await work(conn)
            }
        }
    }
}

/// Builds a real session on a real transport, with the svc36 exchange the bundle's key needs.
public final class RealSessionHostFactory: SessionHostFactory, @unchecked Sendable {
    private let transports: TransportFactory
    private let linkFactory: (@Sendable (Transport) -> SecureLink)?
    private let responders: [Int: Responder]

    public init(
        transports: TransportFactory,
        linkFactory: (@Sendable (Transport) -> SecureLink)? = nil,
        responders: [Int: Responder] = [:]
    ) {
        self.transports = transports
        self.linkFactory = linkFactory
        self.responders = responders
    }

    public func create(target: GlassesTarget, bundle: IdentityBundle?) -> SessionHost {
        let transport = transports.create(link: target.link)
        let trust: TrustExchange? = bundle.map { IdentityTrustExchange(credentials: BundleCredentials(bundle: $0)) }
        let session = if let linkFactory {
            GlassesSession(transport: transport, trust: trust, linkFactory: linkFactory)
        } else {
            GlassesSession(transport: transport, trust: trust)
        }
        for (sid, responder) in responders {
            session.addResponder(serviceId: sid, responder: responder)
        }
        return GlassesSessionHost(session: session)
    }
}
