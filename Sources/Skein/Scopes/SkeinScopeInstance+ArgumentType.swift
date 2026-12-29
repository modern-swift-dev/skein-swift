public extension SkeinScopeInstance {
    /// Resolves an assisted service on the main actor in this scope, naming the argument type that selects the binding.
    ///
    /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
    /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
    /// binding registered for it.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The assisted arguments passed to the provider.
    ///   - argumentType: The argument type the binding was registered with.
    ///   - qualifier: The qualifier selecting the binding, or `nil`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error when the binding cannot produce the requested service.
    @MainActor func get<Service, Arguments>(
        _ type: Service.Type = Service.self,
        arguments: Arguments,
        as argumentType: Arguments.Type,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try get(type, arguments: arguments, qualifier: qualifier)
    }

    /// Resolves an assisted service on the main actor in this scope, naming the argument type that selects the binding.
    ///
    /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
    /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
    /// binding registered for it.
    ///
    /// Nonisolated bindings accept only arguments passed this way.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The assisted arguments passed to the provider.
    ///   - argumentType: The argument type the binding was registered with.
    ///   - qualifier: The qualifier selecting the binding, or `nil`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error when the binding cannot produce the requested service.
    @MainActor func get<Service, Arguments: Sendable>(
        _ type: Service.Type = Service.self,
        arguments: Arguments,
        as argumentType: Arguments.Type,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try get(type, arguments: arguments, qualifier: qualifier)
    }

    /// Resolves an assisted sendable service without actor isolation in this scope, naming the argument type that selects the binding.
    ///
    /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
    /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
    /// binding registered for it.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The assisted arguments passed to the provider.
    ///   - argumentType: The argument type the binding was registered with.
    ///   - qualifier: The qualifier selecting the binding, or `nil`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error when the binding cannot produce the requested service.
    func nonisolatedGet<Service: Sendable, Arguments: Sendable>(
        _ type: Service.Type = Service.self,
        arguments: Arguments,
        as argumentType: Arguments.Type,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try nonisolatedGet(type, arguments: arguments, qualifier: qualifier)
    }

    /// Resolves an assisted sendable service on its registered actor in this scope, naming the argument type that selects the binding.
    ///
    /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
    /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
    /// binding registered for it.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The assisted arguments passed to the provider.
    ///   - argumentType: The argument type the binding was registered with.
    ///   - qualifier: The qualifier selecting the binding, or `nil`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error when the binding cannot produce the requested service.
    func actorGet<Service: Sendable, Arguments: Sendable>(
        _ type: Service.Type = Service.self,
        arguments: Arguments,
        as argumentType: Arguments.Type,
        qualifier: any SkeinQualifier? = nil
    ) async throws -> Service {
        try await actorGet(type, arguments: arguments, qualifier: qualifier)
    }
}
