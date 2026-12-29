import Foundation

/// Owns registered bindings, resolved singleton instances, and active scopes.
///
/// The container synchronizes mutable state for access from concurrent tasks. Once closed,
/// it rejects new resolution and scope-creation operations.
package final class Container: SendableServiceResolver, @unchecked Sendable {
    private enum State {
        case active
        /// Closing has begun, and the task disposes of everything the application owns.
        case closing(Task<Void, Never>)
        case closed
    }

    /// A created service and the binding that created it.
    ///
    /// A final class so that returning a cached service retains one reference instead of copying
    /// the value existential on every lookup.
    ///
    /// `@unchecked Sendable` is required because closing disposes of services on another thread. Read
    /// `value` only under the owner's lock and while the owner is active: disposal replaces it, which
    /// begins after closing. Access to the service itself must respect the binding's isolation.
    package final class CachedInstance: @unchecked Sendable {
        /// The created service, until ``dispose()`` releases it.
        package private(set) var value: Any
        private let binding: Binding

        /// Creates a cached instance.
        ///
        /// - Parameters:
        ///   - value: The created service.
        ///   - binding: The binding that created it.
        package init(value: Any, binding: Binding) {
            self.value = value
            self.binding = binding
        }

        /// Runs the binding's disposer, if any, then releases the service. Call it once.
        ///
        /// A main-actor service is released on the main actor, so its `deinit` runs there when this
        /// was the last reference.
        package func dispose() async {
            if binding.isolation == .mainActor {
                await disposeOnMainActor()
            } else {
                await runDisposer()
                value = ()
            }
        }

        @MainActor private func disposeOnMainActor() async {
            await runDisposer()
            value = ()
        }

        private nonisolated(nonsending) func runDisposer() async {
            switch binding.disposer {
                case let .mainActor(callback): await callback(UncheckedProviderValue(value: value))
                case let .nonisolated(callback): await callback(UncheckedProviderValue(value: value))
                case let .customActor(storage): await storage.invoke(UncheckedProviderValue(value: value))
                case nil: break
            }
        }
    }

    private struct RegisteredScope {
        let scope: any ScopeStorage
        let order: UInt64
        /// Records that closing the application waits for the scope.
        let link: WaitGraph.Wait
    }

    /// The bindings registered under one key, indexed so a resolution needs a single lookup.
    ///
    /// The cached synchronous single is stored here as well. It is guarded by the container's lock.
    private final class BindingEntry {
        /// Every binding for the key in registration order, as graph validation expects.
        let candidates: [Binding]
        /// The single or factory binding, if any.
        let root: Binding?
        /// Scoped bindings by scope kind.
        let scoped: [ObjectIdentifier: Binding]
        /// The created service of a synchronous single binding.
        var single: CachedInstance?

        init(candidates: [Binding]) {
            self.candidates = candidates
            root = candidates.first(where: \.lifetime.isRoot)
            var scoped: [ObjectIdentifier: Binding] = [:]
            for binding in candidates {
                if case let .scoped(scopeType, _) = binding.lifetime, scoped[scopeType] == nil {
                    scoped[scopeType] = binding
                }
            }
            self.scoped = scoped
        }
    }

    /// A declared root and the entry that caches it.
    private struct DeclaredRoot {
        let binding: Binding
        let entry: BindingEntry
    }

    /// Identifies this application in task-local state and creation claims.
    package let owner = OwnerIdentity()
    private let lock: NSRecursiveLock
    private let entries: [BindingKey: BindingEntry]
    private let declaredRoots: [DeclaredRoot]
    /// Custom-actor singles, created once and shared by concurrent resolutions.
    private let asyncSingletons: AsyncCreationCache
    private let completedInstances = CompletedInstances()
    /// Claims that let one thread at a time create each synchronous single or scoped service.
    package let synchronousCreations = SynchronousCreationGate()
    private var scopes: [ScopeIdentity: RegisteredScope] = [:]
    /// Scopes that have begun closing. They no longer occupy their `(kind, ID)` slot in
    /// ``scopes``, but the container still awaits them when it closes.
    private var closingScopes: [ObjectIdentifier: RegisteredScope] = [:]
    private var nextScopeOrder: UInt64 = 0
    /// The number of synchronous factory providers running, which closing waits for.
    private var runningFactories = 0
    /// The disposal task, while it waits for `runningFactories` to reach zero.
    private var factoriesWaiter: CheckedContinuation<Void, Never>?
    private var state: State = .active

    /// Creates a container from a collection of binding modules.
    ///
    /// - Parameter modules: The modules whose bindings the container owns.
    /// - Throws: A configuration error when bindings conflict or declare an invalid root or isolation,
    ///   including ``SkeinError/eagerScopedRoot(type:qualifier:)`` for an eager scoped root.
    package init(modules: [Module]) throws {
        var collected: [BindingKey: [Binding]] = [:]
        var roots: [Binding] = []
        for module in modules {
            for binding in module.bindings {
                var matching = collected[binding.key, default: []]
                if let original = matching.first(where: { existing in
                    switch (existing.lifetime, binding.lifetime) {
                        case (.single, .single),
                             (.single, .factory),
                             (.factory, .single),
                             (.factory, .factory): true
                        case let (.scoped(lhs, _), .scoped(rhs, _)): lhs == rhs
                        default: false
                    }
                }) {
                    throw SkeinConfigurationError(
                        underlying: .duplicateBinding(
                            type: binding.key.typeName,
                            qualifier: binding.key.qualifier?.description
                        ),
                        firstRegistration: original.source,
                        duplicateRegistration: binding.source
                    )
                }
                try Self.validateDynamicIsolation(of: binding)
                // Scope roots are validated structurally; no scope exists at startup to create them in.
                if binding.rootPolicy == .eager, !binding.lifetime.isRoot {
                    throw SkeinError.eagerScopedRoot(
                        type: binding.key.typeName,
                        qualifier: binding.key.qualifier?.description
                    )
                }
                if binding.rootPolicy == .eager, binding.key.argumentType != nil {
                    throw SkeinError.eagerAssistedRoot(
                        type: binding.key.typeName,
                        qualifier: binding.key.qualifier?.description
                    )
                }
                matching.append(binding)
                collected[binding.key] = matching
                if binding.rootPolicy != nil {
                    roots.append(binding)
                }
            }
        }
        let lock = NSRecursiveLock()
        self.lock = lock
        asyncSingletons = AsyncCreationCache(lock: lock)
        let entries = collected.mapValues(BindingEntry.init)
        self.entries = entries
        declaredRoots = roots.compactMap { binding in
            entries[binding.key].map { DeclaredRoot(binding: binding, entry: $0) }
        }
    }

    /// Resolves a service from a root binding on the main actor.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    @MainActor package func get<Service>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try resolveMainActor(type, qualifier: qualifier, arguments: nil)
    }

    /// Resolves a service from a root binding on the main actor, refusing one that was not registered as `Sendable`.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    @MainActor package func getSendable<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try resolveMainActor(type, qualifier: qualifier, arguments: nil, requiresSendable: true)
    }

    /// Resolves an assisted service from a root binding on the main actor.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The arguments passed to the assisted provider, erased with their static type.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    @MainActor package func assistedGet<Service>(
        _ type: Service.Type,
        arguments: AssistedArguments,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try resolveMainActor(type, qualifier: qualifier, arguments: arguments)
    }

    /// Resolves a sendable service from a nonisolated root binding.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    package func nonisolatedGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try resolveNonisolated(type, qualifier: qualifier, arguments: nil)
    }

    /// Resolves an assisted sendable service from a nonisolated root binding.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The sendable arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    package func nonisolatedAssistedGet<Service: Sendable>(
        _ type: Service.Type,
        arguments: some Sendable,
        qualifier: any SkeinQualifier?
    ) throws -> Service {
        try resolveNonisolated(type, qualifier: qualifier, arguments: AssistedArguments(arguments))
    }

    /// Resolves a sendable service from a root binding using its required actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    package func actorGet<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?
    ) async throws -> Service {
        try await resolveActor(type, qualifier: qualifier, arguments: nil)
    }

    /// Resolves an assisted sendable service using its root binding's required actor isolation.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The sendable arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    package func actorAssistedGet<Service: Sendable>(
        _ type: Service.Type,
        arguments: some Sendable,
        qualifier: any SkeinQualifier?
    ) async throws -> Service {
        try await resolveActor(type, qualifier: qualifier, arguments: AssistedArguments(arguments))
    }

    /// Resolves a root binding compatible with main-actor access.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    ///   - requiresSendable: Whether the caller requires the service to be `Sendable`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, or type-mismatch error, or an error from the provider.
    @MainActor package func resolveMainActor<Service>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?,
        arguments: AssistedArguments?,
        requiresSendable: Bool = false
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            let (entry, binding) = try rootBinding(for: key)
            if requiresSendable {
                try requireSendableService(binding)
            }
            let value: Any
            switch binding.provider {
                case let .mainActor(provider):
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self) }
                case let .nonisolated(provider):
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self) }
                case let .mainActorAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self, arguments) }
                case let .nonisolatedAssisted(provider):
                    guard let arguments else {
                        throw missing(key)
                    }
                    try requireSendableArguments(arguments, for: key)
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self, arguments.value) }
                case .customActor,
                     .customActorAssisted:
                    throw isolationError(key, required: "MainActor or nonisolated", actual: binding.isolation)
            }
            return try cast(value, to: type)
        } catch {
            throw resolutionError(error, appending: key, source: rootSource(for: key))
        }
    }

    /// Resolves a root binding compatible with nonisolated access.
    ///
    /// - Parameters:
    ///   - type: The sendable service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, or type-mismatch error, or an error from the provider.
    package func resolveNonisolated<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?,
        arguments: AssistedArguments?
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            let (entry, binding) = try rootBinding(for: key)
            let value: Any
            switch binding.provider {
                case let .nonisolated(provider):
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self) }
                case let .nonisolatedAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self, arguments) }
                case .mainActor,
                     .mainActorAssisted,
                     .customActor,
                     .customActorAssisted:
                    throw isolationError(key, required: "nonisolated", actual: binding.isolation)
            }
            return try cast(value, to: type)
        } catch {
            throw resolutionError(error, appending: key, source: rootSource(for: key))
        }
    }

    /// Resolves a root binding using its required actor isolation.
    ///
    /// A caller cancelled while resolving receives a bare `CancellationError`.
    ///
    /// - Parameters:
    ///   - type: The sendable service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution or type-mismatch error, an error from the provider, or `CancellationError`.
    package func resolveActor<Service: Sendable>(
        _ type: Service.Type,
        qualifier: any SkeinQualifier?,
        arguments: AssistedArguments?
    ) async throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            let (entry, binding) = try rootBinding(for: key)
            try requireSendableService(binding)
            let value = try await resolveAnyActor(key: key, entry: entry, binding: binding, arguments: arguments?.value)
            return try cast(value, to: type)
        } catch {
            if let cancellation = Self.cancellation(from: error) {
                throw cancellation
            }
            throw resolutionError(error, appending: key, source: rootSource(for: key))
        }
    }

    /// Resolves a scoped binding compatible with main-actor access.
    ///
    /// - Parameters:
    ///   - scope: The scope in which to resolve the binding.
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    ///   - requiresSendable: Whether the caller requires the service to be `Sendable`.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, scope-lifecycle, or type-mismatch error, or an error from the provider.
    @MainActor package func resolveMainActorInScope<Kind: SkeinScope, Service>(
        _ scope: SkeinScopeInstance<Kind>, type: Service.Type,
        qualifier: any SkeinQualifier?, arguments: AssistedArguments?,
        requiresSendable: Bool = false
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            try scope.ensureActive()
            let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
            if requiresSendable {
                try requireSendableService(binding)
            }
            if binding.lifetime.isRoot {
                let value: Service = try resolveMainActor(type, qualifier: qualifier, arguments: arguments)
                try scope.ensureActive()
                return value
            }
            let value: Any
            switch binding.provider {
                case let .mainActor(provider): value = try scope.resolve(key: key, binding: binding) { try provider(scope) }
                case let .nonisolated(provider): value = try scope.resolve(key: key, binding: binding) { try provider(scope) }
                case .customActor:
                    throw isolationError(key, required: "MainActor or nonisolated", actual: binding.isolation)
                case .mainActorAssisted,
                     .nonisolatedAssisted,
                     .customActorAssisted:
                    // Unreachable: no registration creates an assisted scoped binding, and an
                    // assisted key never matches a scoped binding, so it resolves the root binding above.
                    throw missing(key)
            }
            return try cast(value, to: type)
        } catch {
            throw resolutionError(error, appending: key, source: preferredBinding(for: key, scopeType: ObjectIdentifier(Kind.self))?.source)
        }
    }

    /// Resolves a scoped binding compatible with nonisolated access.
    ///
    /// - Parameters:
    ///   - scope: The scope in which to resolve the binding.
    ///   - type: The sendable service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, scope-lifecycle, or type-mismatch error, or an error from the provider.
    package func resolveNonisolatedInScope<Kind: SkeinScope, Service: Sendable>(
        _ scope: SkeinScopeInstance<Kind>, type: Service.Type,
        qualifier: any SkeinQualifier?, arguments: AssistedArguments?
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            try scope.ensureActive()
            let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
            if binding.lifetime.isRoot {
                let value: Service = try resolveNonisolated(type, qualifier: qualifier, arguments: arguments)
                try scope.ensureActive()
                return value
            }
            let value: Any
            switch binding.provider {
                case let .nonisolated(provider): value = try scope.resolve(key: key, binding: binding) { try provider(scope) }
                case .mainActor,
                     .customActor:
                    throw isolationError(key, required: "nonisolated", actual: binding.isolation)
                case .mainActorAssisted,
                     .nonisolatedAssisted,
                     .customActorAssisted:
                    // Unreachable: no registration creates an assisted scoped binding, and an
                    // assisted key never matches a scoped binding, so it resolves the root binding above.
                    throw missing(key)
            }
            return try cast(value, to: type)
        } catch {
            throw resolutionError(error, appending: key, source: preferredBinding(for: key, scopeType: ObjectIdentifier(Kind.self))?.source)
        }
    }

    /// Resolves a scoped binding using its required actor isolation.
    ///
    /// A caller cancelled while resolving receives a bare `CancellationError`.
    ///
    /// - Parameters:
    ///   - scope: The scope in which to resolve the binding.
    ///   - type: The sendable service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, scope-lifecycle, or type-mismatch error, an error from the provider, or `CancellationError`.
    package func resolveActorInScope<Kind: SkeinScope, Service: Sendable>(
        _ scope: SkeinScopeInstance<Kind>, type: Service.Type,
        qualifier: any SkeinQualifier?, arguments: AssistedArguments?
    ) async throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            try scope.ensureActive()
            let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
            try requireSendableService(binding)
            if binding.lifetime.isRoot {
                let value: Service = try await resolveActor(type, qualifier: qualifier, arguments: arguments)
                try scope.ensureActive()
                return value
            }
            let value: Any
            let resolver: any Resolver = scope
            switch binding.provider {
                case let .mainActor(provider):
                    value = try await MainActor.run {
                        // Looked up again on the main actor because bindings are not Sendable.
                        let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
                        return try UncheckedProviderValue(value: scope.resolve(key: key, binding: binding) {
                            try provider(resolver)
                        })
                    }.value
                case let .nonisolated(provider):
                    value = try scope.resolve(key: key, binding: binding) { try provider(resolver) }
                case let .customActor(provider):
                    value = try await scope.resolveAsync(key: key, binding: binding) {
                        try await provider.invoke(resolver).value
                    }
                case .mainActorAssisted,
                     .nonisolatedAssisted,
                     .customActorAssisted:
                    // Unreachable: no registration creates an assisted scoped binding, and an
                    // assisted key never matches a scoped binding, so it resolves the root binding above.
                    throw missing(key)
            }
            return try cast(value, to: type)
        } catch {
            if let cancellation = Self.cancellation(from: error) {
                throw cancellation
            }
            throw resolutionError(error, appending: key, source: preferredBinding(for: key, scopeType: ObjectIdentifier(Kind.self))?.source)
        }
    }

    private func resolveAnyActor(
        key: BindingKey, entry: BindingEntry, binding: Binding, arguments: Any?
    ) async throws -> Any {
        let resolver: any Resolver = self
        switch binding.provider {
            case let .mainActor(provider):
                return try await MainActor.run {
                    // Looked up again on the main actor because entries and bindings are not Sendable.
                    let (entry, binding) = try rootBinding(for: key)
                    return try UncheckedProviderValue(value: resolveSynchronousRoot(key: key, entry: entry, binding: binding) {
                        try provider(resolver)
                    })
                }.value
            case let .mainActorAssisted(provider):
                guard let arguments else {
                    throw missing(key)
                }
                let boxed = UncheckedProviderValue(value: arguments)
                return try await MainActor.run {
                    // Looked up again on the main actor because entries and bindings are not Sendable.
                    let (entry, binding) = try rootBinding(for: key)
                    return try UncheckedProviderValue(value: resolveSynchronousRoot(key: key, entry: entry, binding: binding) {
                        try provider(resolver, boxed.value)
                    })
                }.value
            case let .nonisolated(provider):
                return try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(resolver) }
            case let .nonisolatedAssisted(provider):
                guard let arguments else {
                    throw missing(key)
                }
                return try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(resolver, arguments) }
            case let .customActor(provider):
                return try await resolveAsyncRoot(key: key, binding: binding) { try await provider.invoke(resolver).value }
            case let .customActorAssisted(provider):
                guard let arguments else {
                    throw missing(key)
                }
                let boxed = UncheckedProviderValue(value: arguments)
                return try await resolveAsyncRoot(key: key, binding: binding) {
                    try await provider.invoke(resolver, boxed).value
                }
        }
    }

    /// Resolves a synchronous single or factory binding. No lock is held while the provider runs.
    private func resolveSynchronousRoot(
        key: BindingKey, entry: BindingEntry, binding: Binding, provider: () throws -> Any
    ) throws -> Any {
        guard case .single = binding.lifetime else {
            // A factory caches nothing, so concurrent resolutions need no coordination.
            return try withResolution(of: key, context: owner, source: binding.source) {
                try runFactory(provider)
            }
        }
        if let cached = try cachedSingle(in: entry) {
            return cached
        }
        return try withResolution(of: key, context: owner, source: binding.source) {
            try synchronousCreations.withExclusiveCreation(of: key, in: owner) {
                // Checked again: another thread may have created the service, or closing may have
                // begun, while this one waited for the claim.
                if let cached = try cachedSingle(in: entry) {
                    return cached
                }
                let value = try provider()
                // Cached even if closing began meanwhile: closing waits for this creation, then disposes it.
                lock.withLock {
                    let cached = CachedInstance(value: value, binding: binding)
                    entry.single = cached
                    completedInstances.append(cached)
                }
                return value
            }
        }
    }

    /// Runs a synchronous factory provider, which any number of threads may do at once.
    ///
    /// Closing waits for the provider before disposing of anything the service may use, so the service
    /// is not returned once closing has begun.
    ///
    /// - Parameter provider: Creates the service.
    /// - Returns: The created service value.
    /// - Throws: ``SkeinError/applicationClosed``, or the error thrown by `provider`.
    private func runFactory(_ provider: () throws -> Any) throws -> Any {
        try lock.withLock {
            try ensureActive()
            runningFactories += 1
        }
        let result = Swift.Result(catching: provider)
        let (isOpen, waiter) = lock.withLock { () -> (Bool, CheckedContinuation<Void, Never>?) in
            runningFactories -= 1
            guard case .active = state else {
                guard runningFactories == 0 else {
                    return (false, nil)
                }
                defer { factoriesWaiter = nil }
                return (false, factoriesWaiter)
            }
            return (true, nil)
        }
        waiter?.resume()
        let value = try result.get()
        guard isOpen else {
            throw SkeinError.applicationClosed
        }
        return value
    }

    /// Waits until no synchronous factory provider is running. The disposal task calls it once.
    private func waitForFactories() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isIdle = lock.withLock {
                guard runningFactories > 0 else {
                    return true
                }
                factoriesWaiter = continuation
                return false
            }
            if isIdle {
                continuation.resume()
            }
        }
    }

    private func cachedSingle(in entry: BindingEntry) throws -> Any? {
        try lock.withLock {
            try ensureActive()
            return entry.single?.value
        }
    }

    private func resolveAsyncRoot(
        key: BindingKey, binding: Binding,
        provider: @escaping @Sendable () async throws -> Any
    ) async throws -> Any {
        guard case .single = binding.lifetime else {
            return try await asyncSingletons.resolveUncached(
                key: key,
                source: binding.source,
                context: owner,
                container: self,
                ensureActive: { try ensureActive() },
                provider: provider
            )
        }
        return try await asyncSingletons.resolve(
            key: key,
            binding: binding,
            context: owner,
            container: self,
            ensureActive: { try ensureActive() },
            completed: completedInstances,
            provider: provider
        )
    }

    /// Creates and registers an empty scope.
    ///
    /// - Parameters:
    ///   - type: The kind of scope to create.
    ///   - id: The identifier for the scope instance.
    /// - Returns: The newly created scope.
    /// - Throws: ``SkeinError/applicationClosed`` or ``SkeinError/duplicateScope(scope:id:)``.
    package func createScope<Kind: SkeinScope>(
        _ type: Kind.Type, id: some Hashable & Sendable
    ) throws(SkeinError) -> SkeinScopeInstance<Kind> {
        lock.lock()
        defer { lock.unlock() }
        try ensureActive()
        let identity = ScopeIdentity(type: type, id: id)
        guard scopes[identity] == nil else {
            throw .duplicateScope(scope: identity.typeName, id: identity.idDescription)
        }
        let scope = SkeinScopeInstance<Kind>(container: self, identity: identity)
        register(scope, as: identity)
        return scope
    }

    /// Creates and registers a scope seeded with an existing service.
    ///
    /// - Parameters:
    ///   - type: The kind of scope to create.
    ///   - id: The identifier for the scope instance.
    ///   - service: The service instance to place in the scope cache.
    ///   - serviceType: The service type whose scoped binding receives the seed.
    ///   - qualifier: The qualifier selecting the scoped binding, or `nil` for an unqualified binding.
    /// - Returns: The newly created scope.
    /// - Throws: ``SkeinError/applicationClosed``, ``SkeinError/duplicateScope(scope:id:)``, or
    ///   ``SkeinError/missingBinding(type:qualifier:)``.
    package func createScope<Kind: SkeinScope, Service: Sendable>(
        _ type: Kind.Type,
        id: some Hashable & Sendable,
        seeding service: Service,
        as serviceType: Service.Type,
        qualifier: any SkeinQualifier?
    ) throws(SkeinError) -> SkeinScopeInstance<Kind> {
        lock.lock()
        defer { lock.unlock() }
        try ensureActive()
        let identity = ScopeIdentity(type: type, id: id)
        guard scopes[identity] == nil else {
            throw .duplicateScope(scope: identity.typeName, id: identity.idDescription)
        }
        let key = BindingKey(serviceType, qualifier: qualifier)
        guard let binding = entries[key]?.scoped[ObjectIdentifier(Kind.self)] else {
            throw missing(key)
        }
        let scope = SkeinScopeInstance<Kind>(
            container: self,
            identity: identity,
            seededKey: key,
            seededValue: service,
            seededBinding: binding
        )
        register(scope, as: identity)
        return scope
    }

    /// Keeps a new scope until it has closed. Call under ``lock``.
    private func register(_ scope: any ScopeStorage, as identity: ScopeIdentity) {
        scopes[identity] = RegisteredScope(
            scope: scope, order: nextScopeOrder,
            link: WaitGraph.shared.link(.closing(owner), to: .closing(scope.owner))
        )
        nextScopeOrder += 1
    }

    /// Frees a scope's `(kind, ID)` slot because the scope has begun closing.
    ///
    /// A replacement scope with the same kind and ID can be created immediately. The container
    /// keeps tracking the closing scope until ``finishClosingScope(_:)``, so closing the
    /// container still awaits its disposal.
    ///
    /// - Parameters:
    ///   - scope: The scope that has begun closing.
    ///   - identity: The `(kind, ID)` identity under which the scope is registered.
    package func beginClosingScope(_ scope: any ScopeStorage, identity: ScopeIdentity) {
        lock.withLock {
            guard let registered = scopes[identity], registered.scope === scope else {
                return
            }
            scopes.removeValue(forKey: identity)
            closingScopes[ObjectIdentifier(scope)] = registered
        }
    }

    /// Stops tracking a scope that has finished closing.
    ///
    /// - Parameter scope: The scope that has finished closing.
    package func finishClosingScope(_ scope: any ScopeStorage) {
        lock.withLock {
            if let registered = closingScopes.removeValue(forKey: ObjectIdentifier(scope)) {
                WaitGraph.shared.end(registered.link)
            }
        }
    }

    /// Validates the dependency graphs reachable from declared roots.
    ///
    /// Scope roots are validated from the point of view of their scope kind: their dependencies
    /// resolve to same-kind scoped bindings first, then to single and factory bindings.
    ///
    /// - Returns: A report describing bindings that could not be validated statically.
    /// - Throws: A graph configuration error such as a missing binding, invalid lifetime, or cycle.
    package func validateGraph() throws -> GraphValidationReport {
        var opaque: [OpaqueBinding] = []
        var completed: Set<ValidationNodeIdentity> = []
        var active: Set<ValidationNodeIdentity> = []
        var path: [BindingKey] = []
        // Eager roots with assisted arguments were already rejected when the container was created.
        for declared in declaredRoots {
            let root = declared.binding
            try validate(
                root.key, binding: root, parent: nil, path: &path, active: &active,
                completed: &completed, opaque: &opaque
            )
        }
        return GraphValidationReport(opaqueBindings: opaque)
    }

    /// Validates declared roots and resolves eager roots to start the container.
    ///
    /// - Returns: A report describing bindings that could not be validated statically.
    /// - Throws: A graph configuration, resolution, provider, or cancellation error.
    package func validateDeclaredRootsAndStart() async throws -> GraphValidationReport {
        let report = try validateGraph()
        for root in declaredRoots where root.binding.rootPolicy == .eager {
            try Task.checkCancellation()
            do {
                _ = try await resolveAnyActor(key: root.binding.key, entry: root.entry, binding: root.binding, arguments: nil)
            } catch {
                if let cancellation = Self.cancellation(from: error) {
                    throw cancellation
                }
                throw resolutionError(error, appending: root.binding.key, source: root.binding.source)
            }
        }
        return report
    }

    /// Closes all scopes and disposes completed singleton instances.
    ///
    /// Closing is idempotent. Callers wait for disposal to finish, whichever of them started it, except
    /// one that disposal itself waits for: a provider or disposer that closes its own application starts
    /// closing and returns at once.
    /// Custom-actor creations still in progress, in every scope too, are cancelled and awaited.
    /// Synchronous creations still in progress are awaited. Singles they created are disposed; factory
    /// services are not returned to their callers.
    /// Cached references are released as each instance finishes disposal.
    package func close() async {
        await beginClosing()?.finish(waitingFor: .closing(owner))
    }

    /// Stops accepting resolutions and starts disposal, unless closing has already begun.
    ///
    /// - Returns: The disposal task, or `nil` once disposal has finished.
    private func beginClosing() -> Task<Void, Never>? {
        lock.withLock {
            switch state {
                case .active:
                    // Scopes that are already closing are awaited too, so their disposers finish first.
                    let openScopes = (Array(scopes.values) + closingScopes.values)
                        .sorted { $0.order > $1.order }
                        .map(\.scope)
                    let creations = asyncSingletons.creationsInProgress()
                    let task = Task { [self] in
                        await WaitContext.perform(.closing(owner)) { await disposeAll(openScopes, creations) }
                    }
                    state = .closing(task)
                    return task
                case let .closing(task):
                    return task
                case .closed:
                    return nil
            }
        }
    }

    private func disposeAll(
        _ openScopes: [any ScopeStorage], _ creations: [Task<UncheckedProviderValue, Error>]
    ) async {
        // A creation still running would only be disposed, so ask it to stop. A provider that
        // ignores cancellation still finishes, and its result is disposed below.
        for task in creations {
            task.cancel()
        }
        // Scopes close one at a time, but none of their creations has to run until its scope's turn.
        for scope in openScopes {
            scope.cancelCreations()
        }
        for scope in openScopes {
            await scope.beginClosing()?.value
        }
        for task in creations {
            _ = try? await task.value
        }
        await waitForFactories()
        // Synchronous creations that began before closing cache their services; dispose of those too.
        await synchronousCreations.waitUntilIdle(in: owner)
        var completed = lock.withLock {
            for entry in entries.values {
                entry.single = nil
            }
            asyncSingletons.removeAll()
            return completedInstances.removeAll()
        }
        while let instance = completed.popLast() {
            await instance.dispose()
        }
        lock.withLock {
            scopes.removeAll()
            closingScopes.removeAll()
            state = .closed
        }
    }

    /// Runs a synchronous provider while tracking its dependency path.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - context: The identity of the container or scope performing the resolution.
    ///   - source: The binding's registration location, when available.
    ///   - resolve: The resolution operation to execute.
    /// - Returns: The result of `resolve`.
    /// - Throws: A circular-dependency error or an error from `resolve`.
    package func withResolution<Result>(
        of key: BindingKey, context: OwnerIdentity,
        source: SkeinSourceLocation? = nil, _ resolve: () throws -> Result
    ) throws -> Result {
        try checkForCycle(resolving: key, in: context)
        let trace = ResolutionTrace(
            entry: ResolutionTraceEntry(key: key, context: context, source: source),
            parent: ResolutionContext.trace,
            thread: .current
        )
        defer { trace.finish() }
        return try ResolutionContext.$trace.withValue(trace, operation: resolve)
    }

    /// Runs a custom-actor provider while tracking its dependency path.
    ///
    /// - Parameters:
    ///   - entry: The binding being resolved.
    ///   - parent: The path of the resolution that needs the binding, or `nil` for the outermost one.
    ///   - resolve: The provider to run.
    /// - Returns: The result of `resolve`.
    /// - Throws: An error from `resolve`.
    package static func withAsyncResolution<Result>(
        of entry: ResolutionTraceEntry, parent: ResolutionTrace?,
        _ resolve: () async throws -> Result
    ) async throws -> Result {
        let trace = ResolutionTrace(entry: entry, parent: parent, thread: nil)
        defer { trace.finish() }
        return try await ResolutionContext.$trace.withValue(trace) { try await resolve() }
    }

    /// Verifies that a binding is not already being resolved by an enclosing provider.
    ///
    /// - Parameters:
    ///   - key: The key of the binding about to be resolved.
    ///   - context: The identity of the container or scope about to resolve it.
    /// - Throws: ``SkeinError/circularDependency(path:)`` with the bindings along the cycle.
    package func checkForCycle(resolving key: BindingKey, in context: OwnerIdentity) throws(SkeinError) {
        if let cycle = ResolutionContext.trace?.cycle(resolving: key, in: context) {
            throw .circularDependency(path: (cycle.map(\.key) + [key]).map(\.description))
        }
    }

    /// Casts a resolved value to the requested service type.
    ///
    /// - Parameters:
    ///   - value: The resolved provider value.
    ///   - type: The service type expected by the caller.
    /// - Returns: `value` cast to `Service`.
    /// - Throws: A resolved-type-mismatch error when `value` is not a `Service`.
    package func cast<Service>(_ value: Any, to type: Service.Type) throws -> Service {
        guard let resolved = value as? Service else {
            throw SkeinError.resolvedTypeMismatch(
                expected: String(reflecting: type), actual: String(reflecting: Swift.type(of: value))
            )
        }
        return resolved
    }

    private func rootBinding(for key: BindingKey) throws -> (entry: BindingEntry, binding: Binding) {
        guard let entry = entries[key], let binding = entry.root else {
            throw missing(key)
        }
        return (entry, binding)
    }

    private func scopedBinding(for key: BindingKey, scopeType: ObjectIdentifier) throws -> Binding {
        guard let binding = preferredBinding(for: key, scopeType: scopeType) else {
            throw missing(key)
        }
        return binding
    }

    private func preferredBinding(for key: BindingKey, scopeType: ObjectIdentifier) -> Binding? {
        guard let entry = entries[key] else {
            return nil
        }
        return entry.scoped[scopeType] ?? entry.root
    }

    private func rootSource(for key: BindingKey) -> SkeinSourceLocation? {
        entries[key]?.root?.source
    }

    /// The bare error for a caller that was cancelled, also when a nested resolution already wrapped it.
    ///
    /// - Returns: `nil` when the calling task is not cancelled or something else failed.
    private static func cancellation(from error: any Error) -> CancellationError? {
        guard Task.isCancelled else {
            return nil
        }
        let underlying = (error as? SkeinResolutionError)?.underlying ?? error
        return underlying as? CancellationError
    }

    private func resolutionError(
        _ error: any Error, appending key: BindingKey, source: SkeinSourceLocation?
    ) -> SkeinResolutionError {
        if let existing = error as? SkeinResolutionError {
            return existing
        }
        let leaf = ResolutionTraceEntry(key: key, context: owner, source: source).frame
        return SkeinResolutionError(
            underlying: error, path: (ResolutionContext.trace?.errorPath ?? []) + [leaf],
            registeredArgumentTypes: error as? SkeinError == missing(key) ? registeredArgumentTypes(for: key) : []
        )
    }

    /// The argument types of the assisted bindings with a key's service type and qualifier.
    private func registeredArgumentTypes(for key: BindingKey) -> [String] {
        entries.keys
            .filter { $0.type == key.type && $0.qualifier == key.qualifier }
            .compactMap(\.argumentTypeName)
            .sorted()
    }

    private func validate(
        _ key: BindingKey, binding: Binding? = nil, parent: Binding?, path: inout [BindingKey],
        active: inout Set<ValidationNodeIdentity>, completed: inout Set<ValidationNodeIdentity>,
        opaque: inout [OpaqueBinding]
    ) throws {
        path.append(key)
        defer { path.removeLast() }
        let candidates = entries[key]?.candidates ?? []
        guard let binding = binding ?? parent.flatMap({ validationBinding(from: candidates, parent: $0) }) else {
            throw GraphValidationError.missingBinding(
                type: key.typeName, qualifier: key.qualifier?.description, path: path.map(\.description)
            )
        }
        let identity = ValidationNodeIdentity(key: key, lifetime: binding.lifetime)
        if let parent {
            if parent.lifetime.isRoot, case let .scoped(_, scope) = binding.lifetime {
                throw GraphValidationError.rootDependsOnScopedBinding(path: path.map(\.description), scope: scope)
            }
            if case let .scoped(fromType, fromName) = parent.lifetime,
               case let .scoped(toType, toName) = binding.lifetime, fromType != toType {
                throw GraphValidationError.crossScopeDependency(path: path.map(\.description), from: fromName, to: toName)
            }
            if !Self.canDepend(parent.isolation, on: binding) {
                throw GraphValidationError.isolationMismatch(
                    path: path.map(\.description),
                    parent: parent.isolation.description,
                    dependency: binding.isolation.description
                )
            }
        }
        // An illegal dependency that closes a loop is reported as illegal, because that is what
        // resolution meets, whichever binding of the loop is the root.
        if active.contains(identity) {
            throw GraphValidationError.circularDependency(path: path.map(\.description))
        }
        // Every incoming edge must pass lifetime and isolation checks, even when
        // another root has already validated this binding's dependency graph.
        guard !completed.contains(identity) else {
            return
        }
        guard let dependencies = binding.dependencies else {
            opaque.append(.init(
                type: key.typeName,
                qualifier: key.qualifier?.description,
                registration: binding.source,
                isolation: binding.isolation.description
            ))
            completed.insert(identity)
            return
        }
        active.insert(identity)
        defer { active.remove(identity) }
        for dependency in dependencies {
            try validate(
                dependency.key,
                parent: binding,
                path: &path,
                active: &active,
                completed: &completed,
                opaque: &opaque
            )
        }
        completed.insert(identity)
    }

    private func validationBinding(from candidates: [Binding], parent: Binding) -> Binding? {
        switch parent.lifetime {
            case .single,
                 .factory:
                candidates.first(where: \.lifetime.isRoot) ?? candidates.first
            case let .scoped(scopeType, _):
                candidates.first {
                    if case let .scoped(type, _) = $0.lifetime {
                        type == scopeType
                    } else {
                        false
                    }
                } ?? candidates.first(where: \.lifetime.isRoot) ?? candidates.first
        }
    }

    /// Verifies that the application still accepts resolution.
    ///
    /// - Throws: ``SkeinError/applicationClosed`` when closing has begun.
    package func ensureOpen() throws(SkeinError) {
        lock.lock()
        defer { lock.unlock() }
        try ensureActive()
    }

    private func ensureActive() throws(SkeinError) {
        guard case .active = state else {
            throw .applicationClosed
        }
    }

    private func missing(_ key: BindingKey) -> SkeinError {
        .missingBinding(type: key.typeName, qualifier: key.qualifier?.description)
    }

    private func isolationError(
        _ key: BindingKey, required: String, actual: BindingIsolation
    ) -> SkeinError {
        .bindingIsolationMismatch(
            type: key.typeName,
            qualifier: key.qualifier?.description,
            required: required,
            actual: actual.diagnosticName
        )
    }

    /// Refuses to hand a service that may not be Sendable to a caller that requires a Sendable one.
    ///
    /// The two forms of a protocol type, with and without `Sendable`, select the same binding.
    private func requireSendableService(_ binding: Binding) throws(SkeinError) {
        guard binding.isServiceSendable else {
            throw .bindingIsolationMismatch(
                type: binding.key.typeName,
                qualifier: binding.key.qualifier?.description,
                required: "a service registered as Sendable",
                actual: "\(binding.isolation.diagnosticName), registered without Sendable"
            )
        }
    }

    /// Refuses to hand arguments that may not be Sendable to a nonisolated provider.
    private func requireSendableArguments(_ arguments: AssistedArguments, for key: BindingKey) throws(SkeinError) {
        guard arguments.isSendable else {
            throw .bindingIsolationMismatch(
                type: key.typeName,
                qualifier: key.qualifier?.description,
                required: "Sendable arguments",
                actual: "arguments of type \(String(reflecting: arguments.type)), passed without Sendable"
            )
        }
    }

    private static func canDepend(_ parent: BindingIsolation, on dependency: Binding) -> Bool {
        switch parent {
            case .mainActor: dependency.isolation == .mainActor || dependency.isolation == .nonisolated
            case .nonisolated: dependency.isolation == .nonisolated
            // Its dependencies are requested as Sendable.
            case .customActor: dependency.isServiceSendable
        }
    }

    private static func validateDynamicIsolation(of binding: Binding) throws(SkeinError) {
        switch binding.provider {
            case let .customActor(storage):
                try validate(storage.actor, in: .provider, of: binding)
            case let .customActorAssisted(storage):
                try validate(storage.actor, in: .provider, of: binding)
            default: break
        }
        if case let .customActor(storage)? = binding.disposer {
            try validate(storage.actor, in: .disposer, of: binding)
        }
    }

    /// The closure of a binding whose isolation is checked, as named in errors.
    private enum IsolatedClosure: String {
        case provider
        case disposer
    }

    private static func validate(_ actor: ActorIdentity, in closure: IsolatedClosure, of binding: Binding) throws(SkeinError) {
        guard !actor.matches else {
            return
        }
        throw .actorIsolationMismatch(
            type: binding.key.typeName, qualifier: binding.key.qualifier?.description,
            expected: actor.expectedName, actual: "\(actor.actualName ?? "nonisolated"), in the \(closure.rawValue)"
        )
    }
}

private extension BindingIsolation {
    var diagnosticName: String {
        switch self {
            case .mainActor: "MainActor"
            case .nonisolated: "nonisolated"
            case let .customActor(_, name): name
        }
    }
}
