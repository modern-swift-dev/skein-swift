import Foundation

/// A flat, typed scope that inherits bindings from its application.
///
/// A scope may be shared across concurrency domains. Call ``close()`` to dispose completed
/// instances; resolution attempts after closing fail with a scope-lifecycle error.
public final class SkeinScopeInstance<Kind: SkeinScope>: SendableServiceResolver, ScopeStorage, @unchecked Sendable {
    private enum State {
        case active
        /// Closing has begun, and the task disposes of everything the scope owns.
        case closing(Task<Void, Never>)
        case closed
    }

    private let container: Container
    /// Identifies this scope in task-local state and creation claims.
    package let owner = OwnerIdentity()

    /// The identity under which the container tracks this scope.
    package let identity: ScopeIdentity
    private let lock: NSRecursiveLock
    private var state: State = .active
    private var instances: [BindingKey: Container.CachedInstance] = [:]
    /// Custom-actor scoped services, created once and shared by concurrent resolutions.
    private let asyncInstances: AsyncCreationCache
    private let completedInstances = CompletedInstances()

    /// Creates an empty scope managed by a container.
    ///
    /// - Parameters:
    ///   - container: The container that owns the scope.
    ///   - identity: The identity of the scope.
    package init(container: Container, identity: ScopeIdentity) {
        self.container = container
        self.identity = identity
        let lock = NSRecursiveLock()
        self.lock = lock
        asyncInstances = AsyncCreationCache(lock: lock)
    }

    /// Creates a scope with an existing service instance in its cache.
    ///
    /// - Parameters:
    ///   - container: The container that owns the scope.
    ///   - identity: The identity of the scope.
    ///   - seededKey: The binding key associated with the seeded service.
    ///   - seededValue: The service instance placed in the scope cache.
    ///   - seededDisposer: The disposer to invoke for the seeded service when the scope closes.
    package convenience init(
        container: Container,
        identity: ScopeIdentity,
        seededKey: BindingKey,
        seededValue: some Sendable,
        seededDisposer: BindingDisposer?
    ) {
        self.init(container: container, identity: identity)
        let cached = Container.CachedInstance(value: seededValue, disposer: seededDisposer)
        instances[seededKey] = cached
        asyncInstances.seed(cached, for: seededKey)
        completedInstances.append(cached)
    }

    /// Resolves a service in this scope on the main actor.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    @MainActor public func get<Service>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try container.resolveMainActorInScope(
            self, type: type, qualifier: qualifier, arguments: nil
        )
    }

    /// Resolves a service in this scope on the main actor, refusing one that was not registered as `Sendable`.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    @MainActor package func getSendable<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try container.resolveMainActorInScope(
            self, type: type, qualifier: qualifier, arguments: nil, requiresSendable: true
        )
    }

    /// Resolves an assisted service in this scope on the main actor.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    @MainActor public func get<Service>(
        _ type: Service.Type = Service.self,
        arguments: some Any,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try container.resolveMainActorInScope(
            self, type: type, qualifier: qualifier, arguments: AssistedArguments(arguments)
        )
    }

    /// Resolves an assisted service in this scope on the main actor, with sendable arguments.
    ///
    /// Arguments that are not `Sendable` reach main-actor providers only. With a nonisolated binding
    /// this overload is needed; the other throws
    /// ``SkeinError/bindingIsolationMismatch(type:qualifier:required:actual:)``.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    @MainActor public func get<Service>(
        _ type: Service.Type = Service.self,
        arguments: some Sendable,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try container.resolveMainActorInScope(
            self, type: type, qualifier: qualifier, arguments: AssistedArguments(arguments)
        )
    }

    /// Resolves a sendable service in this scope without actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    public func nonisolatedGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try container.resolveNonisolatedInScope(
            self, type: type, qualifier: qualifier, arguments: nil
        )
    }

    /// Resolves an assisted sendable service in this scope without actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The sendable arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    public func nonisolatedGet<Service: Sendable>(
        _ type: Service.Type = Service.self,
        arguments: some Sendable,
        qualifier: any SkeinQualifier? = nil
    ) throws -> Service {
        try container.resolveNonisolatedInScope(
            self, type: type, qualifier: qualifier, arguments: AssistedArguments(arguments)
        )
    }

    /// Resolves a sendable service in this scope using its required actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    public func actorGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) async throws -> Service {
        try await container.resolveActorInScope(
            self, type: type, qualifier: qualifier, arguments: nil
        )
    }

    /// Resolves an assisted sendable service in this scope using its required actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The sendable arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error, a scope-lifecycle error, or an error from the provider.
    public func actorGet<Service: Sendable>(
        _ type: Service.Type = Service.self,
        arguments: some Sendable,
        qualifier: any SkeinQualifier? = nil
    ) async throws -> Service {
        try await container.resolveActorInScope(
            self, type: type, qualifier: qualifier, arguments: AssistedArguments(arguments)
        )
    }

    /// Resolves and caches a synchronous scoped binding.
    ///
    /// No lock is held while the provider runs. One thread at a time creates the service; another
    /// thread that needs it meanwhile waits for it, while other bindings resolve unaffected.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - binding: The scoped binding that supplies the service.
    ///   - provider: The operation that creates the service when it is not cached.
    /// - Returns: The cached or newly created service value.
    /// - Throws: A circular-dependency or scope-lifecycle error, or an error from `provider`.
    package func resolve(
        key: BindingKey, binding: Binding, provider: () throws -> Any
    ) throws -> Any {
        if let cached = try cachedInstance(for: key) {
            return cached.value
        }
        return try container.withResolution(of: key, context: owner, source: binding.source) {
            try container.synchronousCreations.withExclusiveCreation(of: key, in: owner) {
                // Checked again: another thread may have created the service, or closing may have
                // begun, while this one waited for the claim.
                if let cached = try cachedInstance(for: key) {
                    return cached.value
                }
                let value = try provider()
                // Cached even if closing began meanwhile: closing waits for this creation, then disposes it.
                lock.withLock {
                    let cached = Container.CachedInstance(value: value, disposer: binding.disposer)
                    instances[key] = cached
                    completedInstances.append(cached)
                }
                return value
            }
        }
    }

    private func cachedInstance(for key: BindingKey) throws -> Container.CachedInstance? {
        try lock.withLock {
            try ensureActiveLocked()
            return instances[key]
        }
    }

    /// Resolves and caches an asynchronous scoped binding.
    ///
    /// Concurrent requests for the same binding share one in-flight creation. A cancelled
    /// request throws `CancellationError` immediately without cancelling the shared creation.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - binding: The scoped binding that supplies the service.
    ///   - provider: The asynchronous operation that creates the service when it is not cached.
    /// - Returns: The cached or newly created service value.
    /// - Throws: A circular-dependency or scope-lifecycle error, an error from `provider`, or `CancellationError`.
    package func resolveAsync(
        key: BindingKey, binding: Binding,
        provider: @escaping @Sendable () async throws -> Any
    ) async throws -> Any {
        do {
            return try await asyncInstances.resolve(
                key: key,
                binding: binding,
                context: owner,
                container: container,
                ensureActive: { try ensureActiveLocked() },
                completed: completedInstances,
                provider: provider
            )
        } catch where !Task.isCancelled {
            // The application cancels the creations of all its scopes when it begins closing, which
            // may be before this scope's turn to close.
            if lock.withLock({ (try? ensureActiveLocked()) != nil }) {
                try container.ensureOpen()
            }
            throw error
        }
    }

    /// Closes the scope and disposes completed instances in reverse creation order.
    ///
    /// Closing is idempotent. Concurrent callers wait for the first close operation to finish.
    /// A caller that closing itself waits for cannot do that: when a provider or disposer running in this
    /// scope awaits `close()`, the scope begins closing and the call returns before disposal has finished.
    /// The scope finishes closing after that provider or disposer has returned.
    ///
    /// Cancelling the calling task does not cancel disposers, and the call still waits for them.
    ///
    /// Subsequent resolution attempts, including inherited root bindings, fail because the scope is closed.
    /// Custom-actor creations still in progress in this scope are cancelled and awaited, and their results
    /// disposed; a provider that ignores cancellation delays closing until it returns. Factories requested
    /// through the scope belong to the application, so only closing the application waits for them.
    /// Cached references are released as each instance finishes disposal.
    ///
    /// Until it is closed, the scope is owned by the application that created it: the application
    /// keeps the scope and its cached services in memory even when no caller references the scope.
    /// Closing the application closes any scopes that are still open, so their disposers always run eventually.
    ///
    /// The scope's `(kind, ID)` slot is freed as soon as closing begins, so a replacement scope with the
    /// same kind and ID can be created while this one is still disposing. Their lifetimes may overlap.
    /// Closing the application still waits for this scope's disposal to finish.
    public func close() async {
        await beginClosing()?.finish(waitingFor: .closing(owner))
    }

    /// Stops accepting resolutions and starts disposal, unless closing has already begun.
    ///
    /// - Returns: The disposal task, or `nil` once disposal has finished.
    package func beginClosing() -> Task<Void, Never>? {
        let task: Task<Void, Never>? = lock.withLock {
            switch state {
                case .active:
                    let creations = asyncInstances.creationsInProgress()
                    // Erased so the task does not capture the generic scope kind.
                    let scope: any ScopeStorage = self
                    let task = Task {
                        await WaitContext.perform(.closing(scope.owner)) { await scope.disposeAll(creations) }
                    }
                    state = .closing(task)
                    return task
                case let .closing(task):
                    return task
                case .closed:
                    return nil
            }
        }
        // Free the (kind, ID) slot now so a replacement scope can be created while this one is
        // still disposing; the application keeps awaiting this scope. Called after releasing this
        // scope's lock: Skein never takes the application's lock while holding a scope's lock.
        container.beginClosingScope(self, identity: identity)
        return task
    }

    /// Cancels the custom-actor creations in progress, without closing the scope yet.
    package func cancelCreations() {
        for task in asyncInstances.creationsInProgress() {
            task.cancel()
        }
    }

    /// Disposes of everything the scope owns. The disposal task calls it once.
    ///
    /// - Parameter creations: The custom-actor creations that were in progress when closing began.
    package func disposeAll(_ creations: [Task<UncheckedProviderValue, Error>]) async {
        // This task may run before `beginClosing` has freed the slot, and would then finish first.
        container.beginClosingScope(self, identity: identity)
        // A creation still running would only be disposed, so ask it to stop. A provider that
        // ignores cancellation still finishes, and its result is disposed below.
        for task in creations {
            task.cancel()
        }
        for task in creations {
            _ = try? await task.value
        }
        // Synchronous creations that began before closing cache their services; dispose of those too.
        await container.synchronousCreations.waitUntilIdle(in: owner)
        var completed = lock.withLock {
            instances.removeAll()
            asyncInstances.removeAll()
            return completedInstances.removeAll()
        }
        while let instance = completed.popLast() {
            await dispose(instance.value, using: instance.disposer)
        }
        lock.withLock { state = .closed }
        container.finishClosingScope(self)
    }

    /// Verifies that this scope still accepts resolution, including inherited root bindings.
    ///
    /// - Throws: A scope-lifecycle error when closing has begun.
    package func ensureActive() throws {
        try lock.withLock { try ensureActiveLocked() }
    }

    private func ensureActiveLocked() throws {
        guard case .active = state else {
            throw SkeinError.scopeClosed(scope: identity.typeName, id: identity.idDescription)
        }
    }
}
