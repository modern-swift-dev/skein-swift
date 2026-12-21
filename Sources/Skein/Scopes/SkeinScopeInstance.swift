import Foundation

/// A flat, typed scope that inherits bindings from its application.
///
/// A scope may be shared across concurrency domains. Call ``close()`` to dispose completed
/// instances; resolution attempts after closing fail with a scope-lifecycle error.
public final class SkeinScopeInstance<Kind: SkeinScope>: Resolver, ScopeStorage, @unchecked Sendable {
    private enum State { case active, closing, closed }
    private struct InFlight: @unchecked Sendable {
        let identity: AsyncCreationIdentity
        let task: Task<UncheckedProviderValue, Error>
        /// Delivers the creation's result to waiters, which can stop waiting when cancelled.
        let result: SharedCreationResult<UncheckedProviderValue>
        let disposer: BindingDisposer?
    }

    private enum AsyncState: @unchecked Sendable {
        case inFlight(InFlight)
        case resolved(Container.CachedInstance)
    }

    private let container: Container

    /// The identity under which the container tracks this scope.
    package let identity: ScopeIdentity
    private let lock = NSRecursiveLock()
    private var state: State = .active
    private var closeWaiters: [() -> Void] = []
    private var instances: [BindingKey: Container.CachedInstance] = [:]
    private var asyncInstances: [BindingKey: AsyncState] = [:]
    private var completedInstances: [Container.CachedInstance] = []

    /// Creates an empty scope managed by a container.
    ///
    /// - Parameters:
    ///   - container: The container that owns the scope.
    ///   - identity: The identity of the scope.
    package init(container: Container, identity: ScopeIdentity) {
        self.container = container
        self.identity = identity
    }

    /// Creates a scope with an existing service instance in its cache.
    ///
    /// - Parameters:
    ///   - container: The container that owns the scope.
    ///   - identity: The identity of the scope.
    ///   - seededKey: The binding key associated with the seeded service.
    ///   - seededValue: The service instance placed in the scope cache.
    ///   - seededDisposer: The disposer to invoke for the seeded service when the scope closes.
    package init(
        container: Container,
        identity: ScopeIdentity,
        seededKey: BindingKey,
        seededValue: some Sendable,
        seededDisposer: BindingDisposer?
    ) {
        self.container = container
        self.identity = identity
        let cached = Container.CachedInstance(value: seededValue, disposer: seededDisposer)
        instances[seededKey] = cached
        asyncInstances[seededKey] = .resolved(cached)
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
        qualifier: (any SkeinQualifier)?
    ) throws -> Service {
        try container.resolveMainActorInScope(
            self, type: type, qualifier: qualifier, arguments: nil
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
        qualifier: (any SkeinQualifier)? = nil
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
        qualifier: (any SkeinQualifier)?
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
        qualifier: (any SkeinQualifier)? = nil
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
        qualifier: (any SkeinQualifier)?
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
        qualifier: (any SkeinQualifier)? = nil
    ) async throws -> Service {
        try await container.resolveActorInScope(
            self, type: type, qualifier: qualifier, arguments: AssistedArguments(arguments)
        )
    }

    /// Resolves and caches a synchronous scoped binding.
    ///
    /// A cached service is returned under this scope's lock alone. Creating a service also takes the
    /// application's lock first, keeping Skein's lock order (see ``Container/withApplicationLock(_:)``).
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
        if let cached = try lock.withLock({ () throws -> Container.CachedInstance? in
            try ensureActiveLocked()
            return instances[key]
        }) {
            return cached.value
        }
        return try container.withApplicationLock {
            lock.lock()
            defer { lock.unlock() }
            // Checked again: another thread may have created the service or begun closing meanwhile.
            try ensureActiveLocked()
            if let cached = instances[key] {
                return cached.value
            }
            let value = try container.withResolution(
                of: key, context: ObjectIdentifier(self), source: binding.source, provider
            )
            let cached = Container.CachedInstance(value: value, disposer: binding.disposer)
            instances[key] = cached
            completedInstances.append(cached)
            return value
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
        // An inherited creation trace must not reject an already cached value.
        if let cached = try lock.withLock({ () throws -> Container.CachedInstance? in
            try ensureActiveLocked()
            guard case let .resolved(cached) = asyncInstances[key] else {
                return nil
            }
            return cached
        }) {
            return cached.value
        }
        return try await container.withAsyncResolution(
            of: key, context: ObjectIdentifier(self), source: binding.source
        ) {
            let captured = ResolutionContext.trace
            let selected: AsyncState = try self.lock.withLock {
                try self.ensureActiveLocked()
                if let existing = self.asyncInstances[key] {
                    return existing
                }
                let token = UUID()
                let identity = AsyncCreationIdentity(
                    context: ObjectIdentifier(self), token: token, key: key
                )
                let result = SharedCreationResult<UncheckedProviderValue>()
                let task = Task.detached { [self] in
                    do {
                        let value = try await AsyncCreationContext.$current.withValue(identity) {
                            try await ResolutionContext.$trace.withValue(captured) {
                                let value = UncheckedProviderValue(value: try await provider())
                                recordCompletion(key: key, token: token, value: value)
                                return value
                            }
                        }
                        result.complete(with: .success(value))
                        return value
                    } catch {
                        // Forgotten before waiters are resumed, so a later resolution retries the
                        // provider even when every waiter was cancelled before the failure.
                        forgetFailure(key: key, token: token)
                        result.complete(with: .failure(error))
                        throw error
                    }
                }
                let inFlight = InFlight(identity: identity, task: task, result: result, disposer: binding.disposer)
                self.asyncInstances[key] = .inFlight(inFlight)
                return .inFlight(inFlight)
            }
            switch selected {
                case let .resolved(cached): return cached.value
                case let .inFlight(inFlight):
                    let waitEdge = try self.container.beginAsyncWait(on: inFlight.identity)
                    defer { self.container.endAsyncWait(waitEdge) }
                    // A cancelled waiter stops waiting at once, while the shared
                    // creation keeps running and is still cached for other waiters.
                    switch try await inFlight.result.value() {
                        case let .success(value):
                            return try self.finish(key: key, inFlight: inFlight, value: value).value
                        case let .failure(error):
                            // A creation cancelled because the scope closed reports the closure.
                            try self.ensureActive()
                            throw error
                    }
            }
        }
    }

    private func finish(
        key: BindingKey, inFlight: InFlight, value: UncheckedProviderValue
    ) throws -> Container.CachedInstance {
        try lock.withLock {
            try ensureActiveLocked()
            if case let .resolved(cached) = asyncInstances[key] {
                return cached
            }
            throw SkeinError.scopeClosed(scope: identity.typeName, id: identity.idDescription)
        }
    }

    private func recordCompletion(key: BindingKey, token: UUID, value: UncheckedProviderValue) {
        lock.withLock {
            guard case let .inFlight(current) = asyncInstances[key],
                  current.identity.token == token else {
                return
            }
            let cached = Container.CachedInstance(value: value.value, disposer: current.disposer)
            asyncInstances[key] = .resolved(cached)
            completedInstances.append(cached)
        }
    }

    private func forgetFailure(key: BindingKey, token: UUID) {
        lock.withLock {
            if case let .inFlight(current) = asyncInstances[key], current.identity.token == token {
                asyncInstances.removeValue(forKey: key)
            }
        }
    }

    /// Closes the scope and disposes completed instances in reverse creation order.
    ///
    /// Closing is idempotent. Concurrent callers wait for the first close operation to finish,
    /// and subsequent resolution attempts, including inherited root bindings, fail because the scope is closed.
    /// Custom-actor creations still in progress in this scope are cancelled and awaited, and their results
    /// disposed; a provider that ignores cancellation delays closing until it returns.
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
        let owner = ObjectIdentifier(self)
        if DisposalContext.owners.contains(owner) {
            return
        }
        guard var inFlight = lock.withLock({ () -> [InFlight]? in
            guard case .active = state else {
                return nil
            }
            state = .closing
            return asyncInstances.values.compactMap { state in
                guard case let .inFlight(value) = state else {
                    return nil
                }
                return value
            }
        }) else {
            await waitUntilClosed(); return
        }
        // Free the (kind, ID) slot now so a replacement scope can be created while this one is
        // still disposing; the application keeps awaiting this scope. Called after releasing this
        // scope's lock to keep Skein's lock order (see ``Container/withApplicationLock(_:)``).
        container.beginClosingScope(self, identity: identity)

        // A creation still running would only be disposed, so ask it to stop. A provider that
        // ignores cancellation still finishes, and its result is disposed below.
        for pending in inFlight {
            pending.task.cancel()
        }
        await DisposalContext.$owners.withValue(DisposalContext.owners.union([owner])) {
            while let pending = inFlight.popLast() {
                _ = try? await pending.task.value
            }
            var completed = lock.withLock {
                instances.removeAll()
                asyncInstances.removeAll()
                defer { completedInstances.removeAll() }
                return completedInstances
            }
            while let instance = completed.popLast() {
                await dispose(instance.value, using: instance.disposer)
            }
        }
        container.finishClosingScope(self)
        let waiters = lock.withLock {
            state = .closed
            defer { closeWaiters.removeAll() }
            return closeWaiters
        }
        waiters.forEach { $0() }
    }

    private func waitUntilClosed() async {
        await withCheckedContinuation(isolation: nil) { continuation in
            lock.withLock {
                if case .closed = state {
                    continuation.resume()
                } else {
                    closeWaiters.append { continuation.resume() }
                }
            }
        }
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
