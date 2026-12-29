/// Registers a lazily created main-actor singleton.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - onClose: An optional asynchronous callback run when the cached service is disposed.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - provider: The main-actor closure that creates the service.
/// - Returns: A singleton binding for the service.
@MainActor public func single<Service: Sendable>(
    _ type: Service.Type,
    qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID,
    line: UInt = #line,
    provider: @escaping @MainActor (any Resolver) throws -> Service
) -> Binding {
    Binding(
        key: BindingKey(type, qualifier: qualifier),
        lifetime: .single,
        isolation: .mainActor,
        provider: .mainActor { try provider($0) },
        disposer: mainActorDisposer(onClose),
        source: .init(fileID: fileID, line: line),
        isServiceSendable: true
    )
}

/// Registers a main-actor factory that creates a value for each resolution.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - provider: The main-actor closure that creates the service.
/// - Returns: A factory binding for the service.
@MainActor public func factory<Service: Sendable>(
    _ type: Service.Type,
    qualifier: any SkeinQualifier? = nil,
    fileID: String = #fileID,
    line: UInt = #line,
    provider: @escaping @MainActor (any Resolver) throws -> Service
) -> Binding {
    Binding(
        key: BindingKey(type, qualifier: qualifier),
        lifetime: .factory,
        isolation: .mainActor,
        provider: .mainActor { try provider($0) },
        source: .init(fileID: fileID, line: line),
        isServiceSendable: true
    )
}

/// Registers an assisted main-actor factory.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - arguments: The assisted argument type required for resolution.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
///   - provider: The main-actor closure that creates the service from assisted arguments.
/// - Returns: An assisted factory binding for the service.
@MainActor public func factory<Service: Sendable, Arguments>(
    _ type: Service.Type,
    arguments: Arguments.Type,
    qualifier: any SkeinQualifier? = nil,
    fileID: String = #fileID,
    line: UInt = #line,
    provider: @escaping @MainActor (any Resolver, Arguments) throws -> Service
) -> Binding {
    Binding(
        key: BindingKey(type, qualifier: qualifier, argumentType: arguments),
        lifetime: .factory,
        isolation: .mainActor,
        provider: .mainActorAssisted { resolver, value in
            guard let arguments = value as? Arguments else {
                throw argumentMismatch(Arguments.self, value)
            }
            return try provider(resolver, arguments)
        },
        source: .init(fileID: fileID, line: line),
        isServiceSendable: true
    )
}

/// Registers a main-actor service cached once per scope instance.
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
///   - provider: The main-actor closure that creates the service.
/// - Returns: A scoped binding for the service.
@MainActor public func scoped<Service: Sendable>(
    _ type: Service.Type,
    scope: (some SkeinScope).Type,
    qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID,
    line: UInt = #line,
    provider: @escaping @MainActor (any Resolver) throws -> Service
) -> Binding {
    Binding(
        key: BindingKey(type, qualifier: qualifier),
        lifetime: .scoped(type: ObjectIdentifier(scope), typeName: String(reflecting: scope)),
        isolation: .mainActor,
        provider: .mainActor { try provider($0) },
        disposer: mainActorDisposer(onClose),
        source: .init(fileID: fileID, line: line),
        isServiceSendable: true
    )
}

/// Registers a main-actor service cached once per scope instance, with the scope listed first.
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
///   - provider: The main-actor closure that creates the service.
/// - Returns: A scoped binding for the service.
@MainActor public func scoped<Service: Sendable>(
    _ scope: (some SkeinScope).Type,
    _ type: Service.Type,
    qualifier: any SkeinQualifier? = nil,
    onClose: (@MainActor (Service) async -> Void)? = nil,
    fileID: String = #fileID,
    line: UInt = #line,
    provider: @escaping @MainActor (any Resolver) throws -> Service
) -> Binding {
    scoped(type, scope: scope, qualifier: qualifier, onClose: onClose, fileID: fileID, line: line, provider: provider)
}

/// Registers an existing value as a main-actor singleton under its concrete type.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - value: The value to register.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
/// - Returns: A singleton binding for the value.
@MainActor public func instance<Value: Sendable>(
    _ value: Value,
    qualifier: any SkeinQualifier? = nil,
    fileID: String = #fileID,
    line: UInt = #line
) -> Binding {
    instance(Value.self, value: value, qualifier: qualifier, fileID: fileID, line: line)
}

/// Registers an existing value as a main-actor singleton under an explicit service type.
///
/// Swift selects this overload when the service type is `Sendable`. Only services registered this way
/// can be requested as `Sendable`, for example through `actorGet`.
///
/// - Parameters:
///   - type: The service type to register.
///   - value: The value supplied by the binding.
///   - qualifier: The qualifier distinguishing this binding, or `nil`.
///   - fileID: The source file containing the registration.
///   - line: The source line containing the registration.
/// - Returns: A singleton binding for the service.
@MainActor public func instance<Service: Sendable>(
    _ type: Service.Type,
    value: Service,
    qualifier: any SkeinQualifier? = nil,
    fileID: String = #fileID,
    line: UInt = #line
) -> Binding {
    Binding(
        key: BindingKey(type, qualifier: qualifier),
        lifetime: .single,
        isolation: .mainActor,
        provider: .mainActor { _ in value },
        source: .init(fileID: fileID, line: line),
        dependencies: [],
        isServiceSendable: true
    )
}
