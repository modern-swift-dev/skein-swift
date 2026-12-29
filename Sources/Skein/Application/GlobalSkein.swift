import Foundation

/// Stores the process-wide Skein application lifecycle state.
package enum GlobalSkein {
    /// A validated startup operation that has not yet completed.
    package struct Startup: Sendable {
        let token: UUID
        let task: Task<SkeinApplication, Error>

        /// Waits for the startup, unless the startup itself waits for the running code.
        ///
        /// - Throws: The error that made the startup fail.
        fileprivate func finish() async throws {
            guard let wait = try? WaitGraph.shared.begin(waitingFor: .startup(token)) else {
                return
            }
            defer { WaitGraph.shared.end(wait) }
            _ = try await task.value
        }
    }

    /// The current process-wide application lifecycle state.
    package enum State: Sendable {
        /// No application is installed and no startup is running.
        case idle
        /// A validated startup task is running.
        case starting(Startup)
        /// An application is installed and ready for resolution.
        case started(SkeinApplication)
    }

    /// An application or startup that has been stopped and is still disposing of its services.
    fileprivate enum Teardown: Sendable {
        /// An application that is closing.
        case application(SkeinApplication)
        /// A cancelled startup, which closes its unpublished application before it finishes.
        case startup(Startup)

        /// Waits for disposal, unless disposal itself waits for the running code.
        func finish() async {
            switch self {
                case let .application(application): await application.close()
                case let .startup(startup): try? await startup.finish()
            }
        }
    }

    /// Serializes access to the process-wide lifecycle state.
    package static let lock = NSRecursiveLock()
    /// The process-wide lifecycle state protected by ``lock``.
    package nonisolated(unsafe) static var state: State = .idle
    /// Everything stopped that has not finished disposing yet, protected by ``lock``.
    fileprivate nonisolated(unsafe) static var teardowns: [UUID: Teardown] = [:]

    /// Closes the application being uninstalled, and keeps it until it has closed. Call under ``lock``.
    fileprivate static func close(_ application: SkeinApplication) {
        let token = UUID()
        teardowns[token] = .application(application)
        // Detached, because the caller may be a disposer that closing waits for.
        Task.detached {
            await application.close()
            finishTeardown(token)
        }
    }

    /// Cancels the startup in progress, which calls ``finishTeardown(_:)`` when it ends. Call under ``lock``.
    fileprivate static func cancel(_ startup: Startup) {
        teardowns[startup.token] = .startup(startup)
        startup.task.cancel()
    }

    fileprivate static func finishTeardown(_ token: UUID) {
        lock.withLock { teardowns[token] = nil }
    }
}

/// Whether the process-wide Skein application has completed startup.
public var isSkeinStarted: Bool {
    GlobalSkein.lock.withLock {
        if case .started = GlobalSkein.state {
            true
        } else {
            false
        }
    }
}

/// The report produced by validated process-wide startup, when available.
public var currentSkeinValidationReport: GraphValidationReport? {
    GlobalSkein.lock.withLock {
        guard case let .started(application) = GlobalSkein.state else {
            return nil
        }
        return application.startupValidationReport
    }
}

/// Installs the process-wide Skein application on the main actor.
///
/// - Parameter configure: The builder that declares the application's modules.
/// - Throws: ``SkeinError/alreadyStarted`` when an application is already installed,
///   or a configuration error while constructing the application.
@MainActor public func startSkein(
    @SkeinApplicationBuilder _ configure: @MainActor () -> [Module]
) throws {
    let application = try SkeinApplication { configure() }
    try GlobalSkein.lock.withLock {
        guard case .idle = GlobalSkein.state else {
            throw SkeinError.alreadyStarted
        }
        GlobalSkein.state = .started(application)
    }
}

/// Installs the process-wide Skein application if startup has not occurred.
///
/// The builder is not evaluated when an application is already installed or starting. Other threads,
/// such as nonisolated resolution, are not blocked while the application is being built.
///
/// - Parameter configure: The builder that declares the application's modules.
/// - Returns: `true` when this call installed the application; otherwise `false`, including when
///   `configure` itself installed or began starting an application.
/// - Throws: A configuration error while constructing the application.
@discardableResult
@MainActor public func startSkeinIfNeeded(
    @SkeinApplicationBuilder _ configure: @MainActor () -> [Module]
) throws -> Bool {
    let isIdle = GlobalSkein.lock.withLock {
        if case .idle = GlobalSkein.state {
            true
        } else {
            false
        }
    }
    guard isIdle else {
        return false
    }
    // Built outside the lock. Startup only changes state on the main actor, so the state can only
    // have changed if `configure` started Skein itself; the check below keeps that application.
    let application = try SkeinApplication { configure() }
    return GlobalSkein.lock.withLock {
        guard case .idle = GlobalSkein.state else {
            return false
        }
        GlobalSkein.state = .started(application)
        return true
    }
}

/// Builds, validates, and installs the process-wide Skein application.
///
/// - Parameters:
///   - validation: The startup validation policy.
///   - configure: The builder that declares the application's modules.
/// - Throws: ``SkeinError/alreadyStarted`` when another application is installed
///   or starting, or an error produced by construction or validation.
@MainActor public func startSkein(
    validation: ValidationPolicy,
    @SkeinApplicationBuilder _ configure: @MainActor () -> [Module]
) async throws {
    let (startup, isOwner) = try beginValidatedStartup(validation: validation, configure)
    guard isOwner, let startup else {
        throw SkeinError.alreadyStarted
    }
    try await startup.finish()
}

/// Concurrent callers share the same startup task. Only the caller that
/// evaluated the application builder reports that it performed startup.
///
/// - Parameters:
///   - validation: The startup validation policy.
///   - configure: The builder that declares the application's modules.
/// - Returns: `true` when this call created the shared startup task; otherwise `false`, including
///   when `configure` itself installed or began starting an application, which is then kept.
///   Called from an eager root's provider, this returns `false` at once, while the startup that is
///   running that provider is still in progress.
/// - Throws: An error produced by application construction or validation.
@discardableResult
@MainActor public func startSkeinIfNeeded(
    validation: ValidationPolicy,
    @SkeinApplicationBuilder _ configure: @MainActor () -> [Module]
) async throws -> Bool {
    let (startup, isOwner) = try beginValidatedStartup(validation: validation, configure)
    try await startup?.finish()
    return isOwner
}

@MainActor private func beginValidatedStartup(
    validation: ValidationPolicy,
    _ configure: @MainActor () -> [Module]
) throws -> (startup: GlobalSkein.Startup?, isOwner: Bool) {
    if let existing = existingStartup() {
        return existing
    }

    // The builder is main-actor isolated and is evaluated exactly once before
    // validation starts. The task itself owns the asynchronous startup work.
    let modules = configure()
    // Startup only changes state on the main actor, so the state can only have changed if
    // `configure` started Skein itself; keep that application or startup instead of replacing it.
    if let existing = existingStartup() {
        return existing
    }
    let token = UUID()
    let task = Task<SkeinApplication, Error> { @MainActor in
        defer { GlobalSkein.finishTeardown(token) }
        return try await WaitContext.perform(.startup(token)) {
            do {
                let candidate = try await SkeinApplication(validation: validation) { modules }
                do {
                    try Task.checkCancellation()
                    let published = GlobalSkein.lock.withLock {
                        guard case let .starting(startup) = GlobalSkein.state,
                              startup.token == token else {
                            return false
                        }
                        GlobalSkein.state = .started(candidate)
                        return true
                    }
                    guard published else {
                        throw CancellationError()
                    }
                } catch {
                    // An unpublished candidate is never reachable again; dispose of
                    // services created by its eager roots before reporting cancellation.
                    await candidate.close()
                    throw error
                }
                return candidate
            } catch {
                GlobalSkein.lock.withLock {
                    guard case let .starting(startup) = GlobalSkein.state,
                          startup.token == token else {
                        return
                    }
                    GlobalSkein.state = .idle
                }
                throw error
            }
        }
    }
    let startup = GlobalSkein.Startup(token: token, task: task)
    GlobalSkein.lock.withLock {
        // MainActor serialization means no other builder can race this write;
        // the lock also protects readers on nonisolated resolution surfaces.
        GlobalSkein.state = .starting(startup)
    }
    return (startup, true)
}

/// The startup that a validated startup must join instead of starting its own, if any.
///
/// - Returns: `nil` when nothing is installed or starting. Otherwise the running startup, or no
///   startup when an application is already installed.
private func existingStartup() -> (startup: GlobalSkein.Startup?, isOwner: Bool)? {
    switch GlobalSkein.lock.withLock({ GlobalSkein.state }) {
        case let .starting(startup): (startup, false)
        case .started: (nil, false)
        case .idle: nil
    }
}

/// Resolves a main-actor service from the process-wide application.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service>(
    _ type: Service.Type = Service.self,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().get(type, qualifier: qualifier)
}

/// Resolves a sendable service on the main actor from the process-wide application.
///
/// Throws ``SkeinError/bindingIsolationMismatch(type:qualifier:required:actual:)`` when a
/// main-actor binding registered the service under a type that is not `Sendable`.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service: Sendable>(
    _ type: Service.Type = Service.self,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().getSendable(type, qualifier: qualifier)
}

/// Resolves an assisted main-actor service from the process-wide application.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - arguments: The assisted arguments passed to the provider.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service>(
    _ type: Service.Type = Service.self,
    arguments: some Any,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().get(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves an assisted main-actor service from the process-wide application, with sendable arguments.
///
/// Arguments that are not `Sendable` reach main-actor providers only. With a nonisolated binding
/// this overload is needed; the other throws
/// ``SkeinError/bindingIsolationMismatch(type:qualifier:required:actual:)``.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - arguments: The assisted arguments passed to the provider.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service>(
    _ type: Service.Type = Service.self,
    arguments: some Sendable,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().get(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves a sendable nonisolated service from the process-wide application.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func nonisolatedGet<Service: Sendable>(
    _ type: Service.Type = Service.self,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().nonisolatedGet(type, qualifier: qualifier)
}

/// Resolves an assisted sendable nonisolated service from the process-wide application.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - arguments: The assisted arguments passed to the provider.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func nonisolatedGet<Service: Sendable>(
    _ type: Service.Type = Service.self,
    arguments: some Sendable,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().nonisolatedGet(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves a service on its registered custom actor.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func actorGet<Service: Sendable>(
    _ type: Service.Type = Service.self,
    qualifier: any SkeinQualifier? = nil
) async throws -> Service {
    try await installedApplication().actorGet(type, qualifier: qualifier)
}

/// Resolves an assisted service on its registered custom actor.
///
/// - Parameters:
///   - type: The service type to resolve.
///   - arguments: The assisted arguments passed to the provider.
///   - qualifier: The qualifier selecting the binding, or `nil`.
/// - Returns: The resolved service.
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func actorGet<Service: Sendable>(
    _ type: Service.Type = Service.self,
    arguments: some Sendable,
    qualifier: any SkeinQualifier? = nil
) async throws -> Service {
    try await installedApplication().actorGet(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves an assisted service on the main actor from the process-wide application, naming the argument type that selects the binding.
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
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service, Arguments>(
    _ type: Service.Type = Service.self,
    arguments: Arguments,
    as argumentType: Arguments.Type,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().get(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves an assisted service on the main actor from the process-wide application, naming the argument type that selects the binding.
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
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
@MainActor public func get<Service, Arguments: Sendable>(
    _ type: Service.Type = Service.self,
    arguments: Arguments,
    as argumentType: Arguments.Type,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().get(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves an assisted sendable service without actor isolation from the process-wide application, naming the argument type that selects the binding.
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
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func nonisolatedGet<Service: Sendable, Arguments: Sendable>(
    _ type: Service.Type = Service.self,
    arguments: Arguments,
    as argumentType: Arguments.Type,
    qualifier: any SkeinQualifier? = nil
) throws -> Service {
    try installedApplication().nonisolatedGet(type, arguments: arguments, qualifier: qualifier)
}

/// Resolves an assisted sendable service on its registered actor from the process-wide application, naming the argument type that selects the binding.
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
/// - Throws: ``SkeinError/notStarted`` or a resolution error.
public func actorGet<Service: Sendable, Arguments: Sendable>(
    _ type: Service.Type = Service.self,
    arguments: Arguments,
    as argumentType: Arguments.Type,
    qualifier: any SkeinQualifier? = nil
) async throws -> Service {
    try await installedApplication().actorGet(type, arguments: arguments, qualifier: qualifier)
}

private func installedApplication() throws -> SkeinApplication {
    let snapshot: SkeinApplication? = GlobalSkein.lock.withLock {
        guard case let .started(application) = GlobalSkein.state else {
            return nil
        }
        return application
    }
    guard let application = snapshot else {
        throw SkeinError.notStarted
    }
    return application
}

/// Stops process-wide resolution without closing the installed application.
///
/// Stopping uninstalls the process-wide application, so later global resolution throws
/// ``SkeinError/notStarted``. A validated startup still in progress is cancelled instead.
///
/// - Important: Stopping does **not** close the application. Its disposers never run, and
///   its cached services and active scopes are released without disposal. Starting Skein
///   again afterwards leaves the previous application's resources undisposed.
///
/// Skipping disposal is acceptable when the process is about to exit, or in tests whose
/// bindings hold no disposable resources. Otherwise, call ``stopSkeinAndClose()`` to stop
/// and await disposal.
@MainActor public func stopSkein() {
    GlobalSkein.lock.withLock {
        defer { GlobalSkein.state = .idle }
        if case let .starting(startup) = GlobalSkein.state {
            GlobalSkein.cancel(startup)
        }
    }
}

/// Stops the process-wide application and awaits its disposal callbacks.
///
/// A validated startup still in progress is cancelled instead, and this function awaits the
/// cancelled startup, including disposal of any services its eager roots already created.
///
/// Every caller waits for disposal, whichever of them started it: concurrent calls all return once
/// the application has closed, and a call after ``stopSkein()`` waits for the startup it cancelled.
/// Skein can be started again meanwhile.
///
/// When a provider or disposer of the stopped application, or of a startup in progress, awaits this
/// function, it returns before disposal has finished, because disposal waits for that provider or
/// disposer. The application is uninstalled, or the startup cancelled, by the time it returns.
@MainActor public func stopSkeinAndClose() async {
    let teardowns = GlobalSkein.lock.withLock {
        defer { GlobalSkein.state = .idle }
        switch GlobalSkein.state {
            case .idle: break
            case let .starting(startup): GlobalSkein.cancel(startup)
            case let .started(application): GlobalSkein.close(application)
        }
        return GlobalSkein.teardowns.values
    }
    for teardown in teardowns {
        await teardown.finish()
    }
}
