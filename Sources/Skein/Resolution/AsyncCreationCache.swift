import Foundation

/// The shared asynchronous creations of an application or a scope, and the services they produced.
///
/// Concurrent resolutions of one binding share a single creation, which runs in a detached task so
/// that a cancelled waiter stops waiting without cancelling it. The creation records its own outcome
/// before resuming its waiters: a service is cached and recorded for the owner to dispose, and a
/// failure is forgotten so that the next resolution runs the provider again.
///
/// The cache is guarded by its owner's lock, which the owner also holds while it checks or changes
/// its lifecycle state. A creation therefore cannot start once the owner has begun closing, and the
/// owner sees every creation it must await in ``creationsInProgress()``.
///
/// `@unchecked Sendable` is required because the creation tasks, waiting tasks and the owner use the
/// cache from different threads. Every stored property is guarded by `lock`.
/// `AsyncCachedResolutionTests` and `WaiterCancellationTests` exercise these paths.
package final class AsyncCreationCache: @unchecked Sendable {
    private struct InFlight: @unchecked Sendable {
        let identity: AsyncCreationIdentity
        let task: Task<UncheckedProviderValue, Error>
        /// Delivers the creation's result to waiters, which can stop waiting when cancelled.
        let result: SharedCreationResult<UncheckedProviderValue>
        let binding: Binding
        /// The creation's own entry in resolution paths.
        let entry: ResolutionTraceEntry
    }

    private enum State {
        case inFlight(InFlight)
        case resolved(Container.CachedInstance)
    }

    /// What a caller found or started: a service read under the lock, or a creation to wait for.
    private enum Selection {
        case service(UncheckedProviderValue)
        case joined(InFlight)
        /// A creation this caller started, with the wait recorded for it.
        case started(InFlight, WaitGraph.Wait)
    }

    private let lock: NSRecursiveLock
    private var states: [BindingKey: State] = [:]
    /// The factory providers in progress, whose services are not cached.
    private var uncached: [AsyncCreationIdentity: Task<UncheckedProviderValue, Error>] = [:]

    /// Creates an empty cache guarded by its owner's lock.
    ///
    /// - Parameter lock: The lock that guards the owner's lifecycle state.
    package init(lock: NSRecursiveLock) {
        self.lock = lock
    }

    /// Places an existing service in the cache, as if a creation had produced it.
    ///
    /// - Parameters:
    ///   - instance: The service and its disposer.
    ///   - key: The key of the binding the service satisfies.
    package func seed(_ instance: Container.CachedInstance, for key: BindingKey) {
        lock.withLock { states[key] = .resolved(instance) }
    }

    /// Returns the cached service for a binding, creating it once when it is not cached yet.
    ///
    /// A caller cancelled while waiting throws `CancellationError` at once; the shared creation keeps
    /// running for the other waiters. A caller that is already cancelled does not start a creation.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - binding: The binding that supplies the service.
    ///   - context: The identity of the application or scope that owns the cache.
    ///   - container: The application, which tracks the dependency path.
    ///   - ensureActive: Throws the owner's lifecycle error once it has begun closing. Called under the lock.
    ///   - completed: The owner's record of created services, which receives the new service.
    ///   - provider: Creates the service when it is not cached.
    /// - Returns: The cached or newly created service value.
    /// - Throws: The error thrown by `ensureActive`, a circular-dependency error, an error from
    ///   `provider`, or `CancellationError`.
    package func resolve(
        key: BindingKey,
        binding: Binding,
        context: OwnerIdentity,
        container: Container,
        ensureActive: () throws -> Void,
        completed: CompletedInstances,
        provider: @escaping @Sendable () async throws -> Any
    ) async throws -> Any {
        // Cached values cannot introduce a creation cycle. Check before extending
        // the task-local trace, which may outlive the provider in a child task.
        if let cached = try lock.withLock({ () throws -> UncheckedProviderValue? in
            try ensureActive()
            guard case let .resolved(cached) = states[key] else {
                return nil
            }
            return UncheckedProviderValue(value: cached.value)
        }) {
            return cached.value
        }
        // A cancelled caller would not wait for the service, so it must not start creating it.
        try Task.checkCancellation()
        try container.checkForCycle(resolving: key, in: context)
        let trace = ResolutionContext.trace
        let selected: Selection = try lock.withLock {
            try ensureActive()
            switch states[key] {
                case let .resolved(cached): return .service(UncheckedProviderValue(value: cached.value))
                case let .inFlight(inFlight): return .joined(inFlight)
                case nil: break
            }
            let (inFlight, wait) = startCreation(
                key: key, context: context, binding: binding, trace: trace,
                completed: completed, provider: provider
            )
            states[key] = .inFlight(inFlight)
            return .started(inFlight, wait)
        }
        let inFlight: InFlight
        let wait: WaitGraph.Wait
        switch selected {
            case let .service(service):
                return service.value
            case let .started(started, recorded):
                (inFlight, wait) = (started, recorded)
            case let .joined(joined):
                inFlight = joined
                do throws(WaitCycle) {
                    wait = try WaitGraph.shared.begin(waitingFor: .creation(joined.identity))
                } catch {
                    throw SkeinError.circularDependency(path: error.path.map(\.description))
                }
        }
        defer { WaitGraph.shared.end(wait) }
        let outcome = try await inFlight.result.value()
        // A creation that finished, or was cancelled, after the owner began closing reports the closure.
        try lock.withLock { try ensureActive() }
        do {
            return try outcome.get().value
        } catch let error as SkeinResolutionError {
            // The creation's error starts with the creation; show how this caller reached it.
            throw error.path.first == inFlight.entry.frame ? error.reached(through: trace) : error
        }
    }

    /// Runs a factory provider in a task of its own, so that closing the owner can cancel and await it.
    ///
    /// The provider sees the caller's task-local values, and is cancelled when the caller is.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - source: The binding's registration location.
    ///   - context: The identity of the application that owns the cache.
    ///   - container: The application, which tracks the dependency path.
    ///   - ensureActive: Throws the owner's lifecycle error once it has begun closing. Called under the lock.
    ///   - provider: Creates the service.
    /// - Returns: The created service value.
    /// - Throws: The error thrown by `ensureActive`, a circular-dependency error, an error from
    ///   `provider`, or `CancellationError`.
    package func resolveUncached(
        key: BindingKey,
        source: SkeinSourceLocation,
        context: OwnerIdentity,
        container: Container,
        ensureActive: () throws -> Void,
        provider: @escaping @Sendable () async throws -> Any
    ) async throws -> Any {
        try lock.withLock { try ensureActive() }
        try Task.checkCancellation()
        try container.checkForCycle(resolving: key, in: context)
        let identity = AsyncCreationIdentity(context: context, token: UUID(), key: key)
        let entry = ResolutionTraceEntry(key: key, context: context, source: source, creation: identity)
        let trace = ResolutionContext.trace
        let (task, wait) = try lock.withLock {
            try ensureActive()
            let wait = WaitGraph.shared.begin(waitingForNew: .creation(identity))
            let link = WaitGraph.shared.link(.closing(context), to: .creation(identity))
            let task = Task { [self] in
                defer {
                    WaitGraph.shared.finish(.creation(identity))
                    WaitGraph.shared.end(link)
                    lock.withLock { _ = uncached.removeValue(forKey: identity) }
                }
                return try await Container.withAsyncResolution(of: entry, parent: trace) {
                    try await UncheckedProviderValue(value: provider())
                }
            }
            uncached[identity] = task
            return (task, wait)
        }
        defer { WaitGraph.shared.end(wait) }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        try lock.withLock { try ensureActive() }
        return try result.get().value
    }

    /// The tasks of the creations still in progress.
    ///
    /// Call it once the owner has begun closing, under its lock, so that no creation starts afterwards.
    ///
    /// - Returns: The creation tasks, which finish after recording their outcome.
    package func creationsInProgress() -> [Task<UncheckedProviderValue, Error>] {
        lock.withLock {
            uncached.values + states.values.compactMap { state in
                guard case let .inFlight(inFlight) = state else {
                    return nil
                }
                return inFlight.task
            }
        }
    }

    /// Forgets every cached service and creation, once the owner has taken them for disposal.
    package func removeAll() {
        lock.withLock { states.removeAll() }
    }

    private func startCreation(
        key: BindingKey,
        context: OwnerIdentity,
        binding: Binding,
        trace: ResolutionTrace?,
        completed: CompletedInstances,
        provider: @escaping @Sendable () async throws -> Any
    ) -> (InFlight, WaitGraph.Wait) {
        let token = UUID()
        let identity = AsyncCreationIdentity(context: context, token: token, key: key)
        let result = SharedCreationResult<UncheckedProviderValue>()
        let entry = ResolutionTraceEntry(key: key, context: context, source: binding.source, creation: identity, isShared: true)
        let wait = WaitGraph.shared.begin(waitingForNew: .creation(identity))
        // Closing the owner waits for this creation.
        let link = WaitGraph.shared.link(.closing(context), to: .creation(identity))
        let task = Task.detached { [self] in
            defer {
                WaitGraph.shared.finish(.creation(identity))
                WaitGraph.shared.end(link)
            }
            do {
                let value = try await Container.withAsyncResolution(of: entry, parent: trace) {
                    try await UncheckedProviderValue(value: provider())
                }
                recordSuccess(key: key, token: token, value: value, completed: completed)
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
        return (InFlight(identity: identity, task: task, result: result, binding: binding, entry: entry), wait)
    }

    private func recordSuccess(
        key: BindingKey,
        token: UUID,
        value: UncheckedProviderValue,
        completed: CompletedInstances
    ) {
        lock.withLock {
            guard case let .inFlight(current) = states[key], current.identity.token == token else {
                return
            }
            let cached = Container.CachedInstance(value: value.value, binding: current.binding)
            states[key] = .resolved(cached)
            completed.append(cached)
        }
    }

    private func forgetFailure(key: BindingKey, token: UUID) {
        lock.withLock {
            if case let .inFlight(current) = states[key], current.identity.token == token {
                states.removeValue(forKey: key)
            }
        }
    }
}
