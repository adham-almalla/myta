import Foundation

/// Builds the byte pipe for a link.
public protocol TransportFactory: Sendable {
    func create(link: GlassesLink) -> Transport
}
