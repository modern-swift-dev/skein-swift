/// A resolver that knows when a main-actor caller requires a `Sendable` service.
///
/// Separate from ``SkeinResolver`` so that resolvers written outside Skein keep compiling.
package protocol SendableServiceResolver: SkeinResolver {
    /// Resolves a service on the main actor, refusing one that was not registered as `Sendable`.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error thrown by the binding's provider.
    @MainActor func getSendable<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service
}
