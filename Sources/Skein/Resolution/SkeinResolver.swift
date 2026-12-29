/// Resolves registered dependencies from a Skein container.
///
/// Resolvers are sendable. Choose the main-actor, nonisolated, or asynchronous API that
/// matches the isolation of the requested binding.
public protocol SkeinResolver: AnyObject, Sendable {
    /// Resolves a service on the main actor.
    ///
    /// Unlike the forms with one argument, this one cannot tell whether the caller requires the service
    /// to be `Sendable`. Do not name a `Sendable` protocol type here, such as `(any P & Sendable).self`,
    /// for a service registered as `(any P).self`.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func get<Service>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service

    /// Resolves a sendable service without actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func nonisolatedGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service

    /// Resolves a sendable service that may require an actor-isolated provider.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func actorGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) async throws -> Service
}

/// Convenience overloads for resolving inferred or unqualified service types.
public extension SkeinResolver {
    /// Resolves an unqualified service on the main actor.
    ///
    /// - Parameter type: The service type to resolve.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func get<Service>(_ type: Service.Type) throws -> Service {
        try get(type, qualifier: nil)
    }

    /// Resolves an inferred service type on the main actor.
    ///
    /// - Parameter qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func get<Service>(qualifier: any SkeinQualifier? = nil) throws -> Service {
        try get(Service.self, qualifier: qualifier)
    }

    /// Resolves an unqualified sendable service on the main actor.
    ///
    /// Throws ``SkeinError/bindingIsolationMismatch(type:qualifier:required:actual:)`` when a
    /// main-actor binding registered the service under a type that is not `Sendable`.
    ///
    /// - Parameter type: The service type to resolve.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func get<Service: Sendable>(_ type: Service.Type) throws -> Service {
        try resolveSendable(type, qualifier: nil)
    }

    /// Resolves an inferred sendable service type on the main actor.
    ///
    /// Throws ``SkeinError/bindingIsolationMismatch(type:qualifier:required:actual:)`` when a
    /// main-actor binding registered the service under a type that is not `Sendable`.
    ///
    /// - Parameter qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func get<Service: Sendable>(qualifier: any SkeinQualifier? = nil) throws -> Service {
        try resolveSendable(Service.self, qualifier: qualifier)
    }

    /// Resolves an unqualified sendable service without actor isolation.
    ///
    /// - Parameter type: The service type to resolve.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func nonisolatedGet<Service: Sendable>(_ type: Service.Type) throws -> Service {
        try nonisolatedGet(type, qualifier: nil)
    }

    /// Resolves an inferred sendable service type without actor isolation.
    ///
    /// - Parameter qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func nonisolatedGet<Service: Sendable>(qualifier: any SkeinQualifier? = nil) throws -> Service {
        try nonisolatedGet(Service.self, qualifier: qualifier)
    }

    /// Resolves an unqualified sendable service that may require an actor-isolated provider.
    ///
    /// - Parameter type: The service type to resolve.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func actorGet<Service: Sendable>(_ type: Service.Type) async throws -> Service {
        try await actorGet(type, qualifier: nil)
    }

    /// Resolves an inferred sendable service type that may require an actor-isolated provider.
    ///
    /// - Parameter qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    func actorGet<Service: Sendable>(qualifier: any SkeinQualifier? = nil) async throws -> Service {
        try await actorGet(Service.self, qualifier: qualifier)
    }
}

@MainActor
private extension SkeinResolver {
    /// Resolves a service on the main actor, refusing one that was not registered as `Sendable`.
    func resolveSendable<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        // Casting to a final class is much cheaper than to a protocol, and every main-actor lookup of a
        // Sendable service comes through here.
        if let application = self as? SkeinApplication {
            return try application.getSendable(type, qualifier: qualifier)
        }
        if let container = self as? Container {
            return try container.getSendable(type, qualifier: qualifier)
        }
        guard let resolver = self as? any SendableServiceResolver else {
            // A resolver written outside Skein.
            return try get(type, qualifier: qualifier)
        }
        return try resolver.getSendable(type, qualifier: qualifier)
    }
}
