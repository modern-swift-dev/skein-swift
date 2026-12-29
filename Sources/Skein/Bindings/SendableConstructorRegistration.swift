/// Registers a main-actor singleton constructed from resolved dependencies.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - onClose: An optional callback run when the cached service is disposed.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - constructor: The main-actor constructor whose parameter pack declares dependencies.
/// - Returns: A singleton binding with structural dependency metadata.
@MainActor public func single<Service: Sendable, each Dependency>(
    _ type: Service.Type, qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID, line: UInt = #line,
    using constructor: @escaping @MainActor (repeat each Dependency) throws -> Service
) -> Binding {
    var edges: [BindingDependency] = []
    for dependency in repeat (each Dependency).self {
        edges.append(.init(dependency))
    }
    return single(type, qualifier: qualifier, onClose: onClose, fileID: fileID, line: line) { resolver in
        try constructor(repeat resolver.get((each Dependency).self))
    }.withDependencies(edges)
}

/// Registers a main-actor factory constructed from resolved dependencies.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - constructor: The main-actor constructor whose parameter pack declares dependencies.
/// - Returns: A factory binding with structural dependency metadata.
@MainActor public func factory<Service: Sendable, each Dependency>(
    _ type: Service.Type, qualifier: any SkeinQualifier? = nil,
    fileID: String = #fileID, line: UInt = #line,
    using constructor: @escaping @MainActor (repeat each Dependency) throws -> Service
) -> Binding {
    var edges: [BindingDependency] = []
    for dependency in repeat (each Dependency).self {
        edges.append(.init(dependency))
    }
    return factory(type, qualifier: qualifier, fileID: fileID, line: line) { resolver in
        try constructor(repeat resolver.get((each Dependency).self))
    }.withDependencies(edges)
}

/// Registers an assisted main-actor factory constructed from resolved dependencies.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// Label the constructor with `using:`. An unlabelled trailing closure that could also be a provider,
/// which receives a resolver and the arguments, is registered as a provider.
///
/// - Parameters:
///   - type: The service type to register.
///   - arguments: The assisted argument type required for resolution.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - constructor: The main-actor constructor receiving assisted arguments followed by dependencies.
/// - Returns: An assisted factory binding with structural dependency metadata.
@_disfavoredOverload
@MainActor public func factory<Service: Sendable, Arguments, each Dependency>(
    _ type: Service.Type, arguments: Arguments.Type,
    qualifier: any SkeinQualifier? = nil, fileID: String = #fileID, line: UInt = #line,
    using constructor: @escaping @MainActor (Arguments, repeat each Dependency) throws -> Service
) -> Binding {
    // Disfavoured because a trailing closure that ignores its resolver fits a provider and a constructor.
    // Swift would read it as a constructor with a dependency of type `Any`, which only fails when resolved.
    var edges: [BindingDependency] = []
    for dependency in repeat (each Dependency).self {
        edges.append(.init(dependency))
    }
    return factory(type, arguments: arguments, qualifier: qualifier, fileID: fileID, line: line) { resolver, arguments in
        try constructor(arguments, repeat resolver.get((each Dependency).self))
    }.withDependencies(edges)
}

/// Registers a main-actor service cached once per scope instance, constructed from resolved dependencies.
///
/// Dependencies are resolved from the scope: scoped bindings of the same scope kind first, then
/// single and factory bindings. The recorded dependency edges let startup validation traverse
/// this binding when it is declared as a scope root.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - scope: The scope kind that owns cached values.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - onClose: An optional asynchronous callback run when the scoped value is disposed.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - constructor: The main-actor constructor whose parameter pack declares dependencies.
/// - Returns: A scoped binding with structural dependency metadata.
@MainActor public func scoped<Service: Sendable, each Dependency>(
    _ type: Service.Type, scope: (some SkeinScope).Type,
    qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID, line: UInt = #line,
    using constructor: @escaping @MainActor (repeat each Dependency) throws -> Service
) -> Binding {
    var edges: [BindingDependency] = []
    for dependency in repeat (each Dependency).self {
        edges.append(.init(dependency))
    }
    return scoped(type, scope: scope, qualifier: qualifier, onClose: onClose, fileID: fileID, line: line, provider: { resolver in
        try constructor(repeat resolver.get((each Dependency).self))
    }).withDependencies(edges)
}

/// Registers a main-actor scoped service constructed from resolved dependencies, with the scope listed first.
///
/// Dependencies are resolved from the scope: scoped bindings of the same scope kind first, then
/// single and factory bindings.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - scope: The scope kind that owns cached values.
///   - type: The service type to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - onClose: An optional asynchronous callback run when the scoped value is disposed.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - constructor: The main-actor constructor whose parameter pack declares dependencies.
/// - Returns: A scoped binding with structural dependency metadata.
@MainActor public func scoped<Service: Sendable, each Dependency>(
    _ scope: (some SkeinScope).Type, _ type: Service.Type,
    qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID, line: UInt = #line,
    using constructor: @escaping @MainActor (repeat each Dependency) throws -> Service
) -> Binding {
    scoped(type, scope: scope, qualifier: qualifier, onClose: onClose, fileID: fileID, line: line, using: constructor)
}
