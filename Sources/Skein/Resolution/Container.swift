import Foundation

/// Owns registered bindings, resolved singleton instances, and active scopes.
///
/// The container synchronizes mutable state for access from concurrent tasks. Once closed,
/// it rejects new resolution and scope-creation operations.
package final class Container: Resolver, @unchecked Sendable {
    private enum State { case active, closing, closed }

    /// A resolved service and the disposer associated with its binding.
    ///
    /// Access to the type-erased value must continue to respect the binding's isolation.
    /// A final class so that returning a cached service retains one reference instead of copying
    /// the value existential and the disposer on every lookup. Its stored properties are immutable.
    package final class CachedInstance: @unchecked Sendable {
        /// The resolved service value.
        package let value: Any

        /// The disposer to invoke when the owning container or scope closes, if any.
        package let disposer: BindingDisposer?

        /// Creates a cached instance.
        ///
        /// - Parameters:
        ///   - value: The resolved service value.
        ///   - disposer: The disposer to invoke when the owner closes, if any.
        package init(value: Any, disposer: BindingDisposer?) {
            self.value = value
            self.disposer = disposer
        }
    }

    private struct InFlight: @unchecked Sendable {
        let identity: AsyncCreationIdentity
        let task: Task<UncheckedProviderValue, Error>
        /// Delivers the creation's result to waiters, which can stop waiting when cancelled.
        let result: SharedCreationResult<UncheckedProviderValue>
        let disposer: BindingDisposer?
    }

    private enum AsyncSingletonState: @unchecked Sendable {
        case inFlight(InFlight)
        case resolved(CachedInstance)
    }

    private struct RegisteredScope {
        let scope: any ScopeStorage
        let order: UInt64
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

    private let lock = NSRecursiveLock()
    private let entries: [BindingKey: BindingEntry]
    private let declaredRoots: [DeclaredRoot]
    private var asyncSingletons: [BindingKey: AsyncSingletonState] = [:]
    private var completedInstances: [CachedInstance] = []
    private var asyncWaitEdges: [AsyncCreationIdentity: Set<AsyncCreationIdentity>] = [:]
    private var scopes: [ScopeIdentity: RegisteredScope] = [:]
    /// Scopes that have begun closing. They no longer occupy their `(kind, ID)` slot in
    /// ``scopes``, but the container still awaits them when it closes.
    private var closingScopes: [ObjectIdentifier: RegisteredScope] = [:]
    private var nextScopeOrder: UInt64 = 0
    private var state: State = .active
    private var closeWaiters: [() -> Void] = []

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
        qualifier: (any SkeinQualifier)?
    ) throws -> Service {
        try resolveMainActor(type, qualifier: qualifier, arguments: nil)
    }

    /// Resolves an assisted service from a root binding on the main actor.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - arguments: The arguments passed to the assisted provider.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution error or an error from the binding's provider.
    @MainActor package func assistedGet<Service>(
        _ type: Service.Type,
        arguments: some Any,
        qualifier: (any SkeinQualifier)?
    ) throws -> Service {
        try resolveMainActor(type, qualifier: qualifier, arguments: AssistedArguments(arguments))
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
        qualifier: (any SkeinQualifier)?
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
        qualifier: (any SkeinQualifier)?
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
        qualifier: (any SkeinQualifier)?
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
        qualifier: (any SkeinQualifier)?
    ) async throws -> Service {
        try await resolveActor(type, qualifier: qualifier, arguments: AssistedArguments(arguments))
    }

    /// Resolves a root binding compatible with main-actor access.
    ///
    /// - Parameters:
    ///   - type: The service type to resolve.
    ///   - qualifier: The qualifier selecting a binding, or `nil` for an unqualified binding.
    ///   - arguments: Assisted arguments, erased with the static type that selects the binding, or `nil` for a non-assisted binding.
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, or type-mismatch error, or an error from the provider.
    @MainActor package func resolveMainActor<Service>(
        _ type: Service.Type,
        qualifier: (any SkeinQualifier)?,
        arguments: AssistedArguments?
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            let (entry, binding) = try rootBinding(for: key)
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
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try resolveSynchronousRoot(key: key, entry: entry, binding: binding) { try provider(self, arguments) }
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
        qualifier: (any SkeinQualifier)?,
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
        qualifier: (any SkeinQualifier)?,
        arguments: AssistedArguments?
    ) async throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            let (entry, binding) = try rootBinding(for: key)
            let value = try await resolveAnyActor(key: key, entry: entry, binding: binding, arguments: arguments?.value)
            return try cast(value, to: type)
        } catch let error as CancellationError where Task.isCancelled {
            throw error
        } catch {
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
    /// - Returns: The resolved service.
    /// - Throws: A resolution, isolation, scope-lifecycle, or type-mismatch error, or an error from the provider.
    @MainActor package func resolveMainActorInScope<Kind: SkeinScope, Service>(
        _ scope: SkeinScopeInstance<Kind>, type: Service.Type,
        qualifier: (any SkeinQualifier)?, arguments: AssistedArguments?
    ) throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            try scope.ensureActive()
            let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
            if binding.lifetime.isRoot {
                let value: Service = try resolveMainActor(type, qualifier: qualifier, arguments: arguments)
                try scope.ensureActive()
                return value
            }
            let value: Any
            switch binding.provider {
                case let .mainActor(provider): value = try scope.resolve(key: key, binding: binding) { try provider(scope) }
                case let .nonisolated(provider): value = try scope.resolve(key: key, binding: binding) { try provider(scope) }
                case let .mainActorAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try scope.resolve(key: key, binding: binding) { try provider(scope, arguments) }
                case let .nonisolatedAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try scope.resolve(key: key, binding: binding) { try provider(scope, arguments) }
                case .customActor,
                     .customActorAssisted:
                    throw isolationError(key, required: "MainActor or nonisolated", actual: binding.isolation)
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
        qualifier: (any SkeinQualifier)?, arguments: AssistedArguments?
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
                case let .nonisolatedAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try scope.resolve(key: key, binding: binding) { try provider(scope, arguments) }
                case .mainActor,
                     .mainActorAssisted,
                     .customActor,
                     .customActorAssisted:
                    throw isolationError(key, required: "nonisolated", actual: binding.isolation)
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
        qualifier: (any SkeinQualifier)?, arguments: AssistedArguments?
    ) async throws -> Service {
        let key = BindingKey(type, qualifier: qualifier, argumentType: arguments?.type)
        do {
            try scope.ensureActive()
            let binding = try scopedBinding(for: key, scopeType: ObjectIdentifier(Kind.self))
            if binding.lifetime.isRoot {
                let value: Service = try await resolveActor(type, qualifier: qualifier, arguments: arguments)
                try scope.ensureActive()
                return value
            }
            let value: Any
            let resolver: any Resolver = scope
            switch binding.provider {
                case let .mainActor(provider):
                    let boxedBinding = UncheckedBinding(value: binding)
                    value = try await MainActor.run {
                        try UncheckedProviderValue(value: scope.resolve(key: key, binding: boxedBinding.value) {
                            try provider(resolver)
                        })
                    }.value
                case let .mainActorAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    let boxedArguments = UncheckedProviderValue(value: arguments)
                    let boxedBinding = UncheckedBinding(value: binding)
                    value = try await MainActor.run {
                        try UncheckedProviderValue(value: scope.resolve(key: key, binding: boxedBinding.value) {
                            try provider(resolver, boxedArguments.value)
                        })
                    }.value
                case let .nonisolated(provider):
                    value = try scope.resolve(key: key, binding: binding) { try provider(resolver) }
                case let .nonisolatedAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    value = try scope.resolve(key: key, binding: binding) { try provider(resolver, arguments) }
                case let .customActor(provider):
                    value = try await scope.resolveAsync(key: key, binding: binding) {
                        try await provider.invoke(resolver).value
                    }
                case let .customActorAssisted(provider):
                    guard let arguments = arguments?.value else {
                        throw missing(key)
                    }
                    let boxed = UncheckedProviderValue(value: arguments)
                    value = try await scope.resolveAsync(key: key, binding: binding) {
                        try await provider.invoke(resolver, boxed).value
                    }
            }
            return try cast(value, to: type)
        } catch let error as CancellationError where Task.isCancelled {
            throw error
        } catch {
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

    private func resolveSynchronousRoot(
        key: BindingKey, entry: BindingEntry, binding: Binding, provider: () throws -> Any
    ) throws -> Any {
        lock.lock()
        defer { lock.unlock() }
        try ensureActive()
        if let cached = entry.single {
            return cached.value
        }
        let value = try withResolution(of: key, context: ObjectIdentifier(self), source: binding.source, provider)
        if case .single = binding.lifetime {
            let cached = CachedInstance(value: value, disposer: binding.disposer)
            entry.single = cached
            completedInstances.append(cached)
        }
        return value
    }

    private func resolveAsyncRoot(
        key: BindingKey, binding: Binding,
        provider: @escaping @Sendable () async throws -> Any
    ) async throws -> Any {
        guard case .single = binding.lifetime else {
            try lock.withLock { try ensureActive() }
            let value = try await withAsyncResolution(
                of: key, context: ObjectIdentifier(self), source: binding.source, provider
            )
            try lock.withLock { try ensureActive() }
            return value
        }
        // Cached values cannot introduce a creation cycle. Check before extending
        // the task-local trace, which may outlive the provider in a child task.
        if let cached = try lock.withLock({ () throws -> CachedInstance? in
            try ensureActive()
            guard case let .resolved(cached) = asyncSingletons[key] else {
                return nil
            }
            return cached
        }) {
            return cached.value
        }
        return try await withAsyncResolution(of: key, context: ObjectIdentifier(self), source: binding.source) {
            let captured = ResolutionContext.trace
            let selected: AsyncSingletonState = try lock.withLock {
                try ensureActive()
                if let existing = asyncSingletons[key] {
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
                                recordAsyncSingletonCompletion(key: key, token: token, value: value)
                                return value
                            }
                        }
                        result.complete(with: .success(value))
                        return value
                    } catch {
                        result.complete(with: .failure(error))
                        throw error
                    }
                }
                let inFlight = InFlight(identity: identity, task: task, result: result, disposer: binding.disposer)
                asyncSingletons[key] = .inFlight(inFlight)
                return .inFlight(inFlight)
            }
            switch selected {
                case let .resolved(cached): return cached.value
                case let .inFlight(inFlight):
                    let waitEdge = try beginAsyncWait(on: inFlight.identity)
                    defer { endAsyncWait(waitEdge) }
                    // A cancelled waiter stops waiting at once, while the shared
                    // creation keeps running and is still cached for other waiters.
                    switch try await inFlight.result.value() {
                        case let .success(value):
                            return try finishAsyncSingleton(key: key, inFlight: inFlight, value: value).value
                        case let .failure(error):
                            lock.withLock {
                                if case let .inFlight(current) = asyncSingletons[key],
                                   current.identity.token == inFlight.identity.token {
                                    asyncSingletons.removeValue(forKey: key)
                                }
                            }
                            throw error
                    }
            }
        }
    }

    private func finishAsyncSingleton(
        key: BindingKey, inFlight: InFlight, value: UncheckedProviderValue
    ) throws -> CachedInstance {
        try lock.withLock {
            try ensureActive()
            if case let .resolved(cached) = asyncSingletons[key] {
                return cached
            }
            // The provider task records success before publishing its result.
            // Reaching this branch means closure state was invalidated.
            throw SkeinError.applicationClosed
        }
    }

    private func recordAsyncSingletonCompletion(
        key: BindingKey, token: UUID, value: UncheckedProviderValue
    ) {
        lock.withLock {
            guard case let .inFlight(current) = asyncSingletons[key],
                  current.identity.token == token else {
                return
            }
            let cached = CachedInstance(value: value.value, disposer: current.disposer)
            asyncSingletons[key] = .resolved(cached)
            completedInstances.append(cached)
        }
    }

    /// Creates and registers an empty scope.
    ///
    /// - Parameters:
    ///   - type: The kind of scope to create.
    ///   - id: The identifier for the scope instance.
    /// - Returns: The newly created scope.
    /// - Throws: An application-lifecycle error or a duplicate-scope error.
    package func createScope<Kind: SkeinScope>(
        _ type: Kind.Type, id: some Hashable & Sendable
    ) throws -> SkeinScopeInstance<Kind> {
        try lock.withLock {
            try ensureActive()
            let identity = ScopeIdentity(type: type, id: id)
            guard scopes[identity] == nil else {
                throw SkeinError.duplicateScope(scope: identity.typeName, id: identity.idDescription)
            }
            let scope = SkeinScopeInstance<Kind>(container: self, identity: identity)
            scopes[identity] = RegisteredScope(scope: scope, order: nextScopeOrder)
            nextScopeOrder += 1
            return scope
        }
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
    /// - Throws: An application-lifecycle, duplicate-scope, or missing-binding error.
    package func createScope<Kind: SkeinScope, Service: Sendable>(
        _ type: Kind.Type,
        id: some Hashable & Sendable,
        seeding service: Service,
        as serviceType: Service.Type,
        qualifier: (any SkeinQualifier)?
    ) throws -> SkeinScopeInstance<Kind> {
        try lock.withLock {
            try ensureActive()
            let identity = ScopeIdentity(type: type, id: id)
            guard scopes[identity] == nil else {
                throw SkeinError.duplicateScope(scope: identity.typeName, id: identity.idDescription)
            }
            let key = BindingKey(serviceType, qualifier: qualifier)
            guard let binding = entries[key]?.scoped[ObjectIdentifier(type)] else {
                throw missing(key)
            }
            let scope = SkeinScopeInstance<Kind>(
                container: self,
                identity: identity,
                seededKey: key,
                seededValue: service,
                seededDisposer: binding.disposer
            )
            scopes[identity] = RegisteredScope(scope: scope, order: nextScopeOrder)
            nextScopeOrder += 1
            return scope
        }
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
            _ = closingScopes.removeValue(forKey: ObjectIdentifier(scope))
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
        for declared in declaredRoots {
            let root = declared.binding
            if root.rootPolicy == .eager, root.key.argumentType != nil {
                throw SkeinError.eagerAssistedRoot(
                    type: root.key.typeName, qualifier: root.key.qualifier?.description
                )
            }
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
            _ = try await resolveAnyActor(key: root.binding.key, entry: root.entry, binding: root.binding, arguments: nil)
        }
        return report
    }

    /// Closes all scopes and disposes completed singleton instances.
    ///
    /// Closing is idempotent. Concurrent callers wait for the first close operation to finish.
    /// Cached references are released as each instance finishes disposal.
    package func close() async {
        let owner = ObjectIdentifier(self)
        if DisposalContext.owners.contains(owner) {
            return
        }
        guard var work = lock.withLock({ () -> (scopes: [any ScopeStorage], inFlight: [InFlight])? in
            guard case .active = state else {
                return nil
            }
            state = .closing
            // Scopes that are already closing are awaited too, so their disposers finish first.
            let activeScopes = (Array(scopes.values) + closingScopes.values)
                .sorted { $0.order > $1.order }
                .map(\.scope)
            let tasks = asyncSingletons.values.compactMap { state -> InFlight? in
                guard case let .inFlight(value) = state else {
                    return nil
                }
                return value
            }
            return (activeScopes, tasks)
        }) else {
            await waitUntilClosed(); return
        }

        await DisposalContext.$owners.withValue(DisposalContext.owners.union([owner])) {
            for scope in work.scopes {
                await scope.close()
            }
            work.scopes.removeAll()
            // Creations already run concurrently. Drop each task handle after
            // joining so completed tasks do not retain values during disposal.
            while let inFlight = work.inFlight.popLast() {
                _ = try? await inFlight.task.value
            }
            var completed = lock.withLock {
                for entry in entries.values {
                    entry.single = nil
                }
                asyncSingletons.removeAll()
                defer { completedInstances.removeAll() }
                return completedInstances
            }
            while let instance = completed.popLast() {
                await dispose(instance.value, using: instance.disposer)
            }
        }

        let waiters = lock.withLock {
            asyncWaitEdges.removeAll()
            scopes.removeAll(); closingScopes.removeAll(); state = .closed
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

    /// Executes a synchronous resolution operation while tracking its dependency path.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - context: The identity of the container or scope performing the resolution.
    ///   - source: The binding's registration location, when available.
    ///   - resolve: The resolution operation to execute.
    /// - Returns: The result of `resolve`.
    /// - Throws: A circular-dependency error or an error from `resolve`.
    package func withResolution<Result>(
        of key: BindingKey, context: ObjectIdentifier,
        source: SkeinSourceLocation? = nil, _ resolve: () throws -> Result
    ) throws -> Result {
        let trace = ResolutionContext.trace
        if let cycle = trace?.cycle(resolving: key, in: context) {
            throw SkeinError.circularDependency(path: (cycle.map(\.key) + [key]).map(\.description))
        }
        let entry = ResolutionTraceEntry(key: key, context: context, source: source)
        return try ResolutionContext.$trace.withValue(ResolutionTrace(entry: entry, parent: trace), operation: resolve)
    }

    /// Executes an asynchronous resolution operation while tracking its dependency path.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being resolved.
    ///   - context: The identity of the container or scope performing the resolution.
    ///   - source: The binding's registration location, when available.
    ///   - resolve: The asynchronous resolution operation to execute.
    /// - Returns: The result of `resolve`.
    /// - Throws: A circular-dependency error or an error from `resolve`.
    package func withAsyncResolution<Result>(
        of key: BindingKey, context: ObjectIdentifier,
        source: SkeinSourceLocation? = nil,
        _ resolve: () async throws -> Result
    ) async throws -> Result {
        let trace = ResolutionContext.trace
        if let cycle = trace?.cycle(resolving: key, in: context) {
            throw SkeinError.circularDependency(path: (cycle.map(\.key) + [key]).map(\.description))
        }
        let entry = ResolutionTraceEntry(key: key, context: context, source: source)
        return try await ResolutionContext.$trace.withValue(ResolutionTrace(entry: entry, parent: trace), operation: resolve)
    }

    /// Records a wait on an in-flight asynchronous creation.
    ///
    /// - Parameter target: The creation whose result the current creation will await.
    /// - Returns: The recorded wait edge, or `nil` when no asynchronous creation is active.
    /// - Throws: A circular-dependency error when adding the wait would create a cycle.
    package func beginAsyncWait(on target: AsyncCreationIdentity) throws -> AsyncWaitEdge? {
        guard let source = AsyncCreationContext.current else {
            return nil
        }
        return try lock.withLock {
            var visited: Set<AsyncCreationIdentity> = []
            if let path = asyncWaitPath(from: target, to: source, visited: &visited) {
                throw SkeinError.circularDependency(
                    path: ([source] + path).map(\.key.description)
                )
            }
            asyncWaitEdges[source, default: []].insert(target)
            return AsyncWaitEdge(source: source, target: target)
        }
    }

    /// Removes a previously recorded asynchronous wait.
    ///
    /// - Parameter edge: The wait edge to remove, or `nil` when no edge was recorded.
    package func endAsyncWait(_ edge: AsyncWaitEdge?) {
        guard let edge else {
            return
        }
        lock.withLock {
            asyncWaitEdges[edge.source]?.remove(edge.target)
            if asyncWaitEdges[edge.source]?.isEmpty == true {
                asyncWaitEdges.removeValue(forKey: edge.source)
            }
        }
    }

    private func asyncWaitPath(
        from current: AsyncCreationIdentity,
        to goal: AsyncCreationIdentity,
        visited: inout Set<AsyncCreationIdentity>
    ) -> [AsyncCreationIdentity]? {
        if current == goal {
            return [current]
        }
        guard visited.insert(current).inserted else {
            return nil
        }
        for next in asyncWaitEdges[current] ?? [] {
            if let suffix = asyncWaitPath(from: next, to: goal, visited: &visited) {
                return [current] + suffix
            }
        }
        return nil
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

    private func resolutionError(
        _ error: any Error, appending key: BindingKey, source: SkeinSourceLocation?
    ) -> SkeinResolutionError {
        if let existing = error as? SkeinResolutionError {
            return existing
        }
        let frames = (ResolutionContext.trace?.entries ?? []).map {
            SkeinResolutionFrame(
                type: $0.key.typeName,
                qualifier: $0.key.qualifier?.description,
                argumentType: $0.key.argumentTypeName,
                registration: $0.source
            )
        }
        let leaf = SkeinResolutionFrame(
            type: key.typeName,
            qualifier: key.qualifier?.description,
            argumentType: key.argumentTypeName,
            registration: source
        )
        return SkeinResolutionError(underlying: error, path: frames + [leaf])
    }

    private func validate(
        _ key: BindingKey, binding: Binding? = nil, parent: Binding?, path: inout [BindingKey],
        active: inout Set<ValidationNodeIdentity>, completed: inout Set<ValidationNodeIdentity>,
        opaque: inout [OpaqueBinding]
    ) throws {
        path.append(key)
        defer { path.removeLast() }
        let candidates = entries[key]?.candidates ?? []
        guard let binding = binding ?? validationBinding(from: candidates, parent: parent) else {
            throw GraphValidationError.missingBinding(
                type: key.typeName, qualifier: key.qualifier?.description, path: path.map(\.description)
            )
        }
        let identity = ValidationNodeIdentity(key: key, lifetime: binding.lifetime)
        if active.contains(identity) {
            throw GraphValidationError.circularDependency(path: path.map(\.description))
        }
        if let parent {
            if parent.lifetime.isRoot, case let .scoped(_, scope) = binding.lifetime {
                throw GraphValidationError.rootDependsOnScopedBinding(path: path.map(\.description), scope: scope)
            }
            if case let .scoped(fromType, fromName) = parent.lifetime,
               case let .scoped(toType, toName) = binding.lifetime, fromType != toType {
                throw GraphValidationError.crossScopeDependency(path: path.map(\.description), from: fromName, to: toName)
            }
            if !Self.canDepend(parent.isolation, on: binding.isolation) {
                throw GraphValidationError.isolationMismatch(
                    path: path.map(\.description),
                    parent: parent.isolation.description,
                    dependency: binding.isolation.description
                )
            }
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

    private func validationBinding(from candidates: [Binding], parent: Binding?) -> Binding? {
        guard let parent else {
            return candidates.first(where: \.lifetime.isRoot) ?? candidates.first
        }
        switch parent.lifetime {
            case .single,
                 .factory:
                return candidates.first(where: \.lifetime.isRoot) ?? candidates.first
            case let .scoped(scopeType, _):
                return candidates.first {
                    if case let .scoped(type, _) = $0.lifetime {
                        type == scopeType
                    } else {
                        false
                    }
                } ?? candidates.first(where: \.lifetime.isRoot) ?? candidates.first
        }
    }

    private func ensureActive() throws {
        guard case .active = state else {
            throw SkeinError.applicationClosed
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

    private static func canDepend(_ parent: BindingIsolation, on dependency: BindingIsolation) -> Bool {
        switch parent {
            case .mainActor: dependency == .mainActor || dependency == .nonisolated
            case .nonisolated: dependency == .nonisolated
            case .customActor: true
        }
    }

    private static func validateDynamicIsolation(of binding: Binding) throws {
        let providers: [(ObjectIdentifier, ObjectIdentifier?, String)] = switch binding.provider {
            case let .customActor(storage):
                [(storage.expectedActorID, storage.actualActorID, storage.actorName)]
            case let .customActorAssisted(storage):
                [(storage.expectedActorID, storage.actualActorID, storage.actorName)]
            default: []
        }
        var checks = providers
        if case let .customActor(storage)? = binding.disposer {
            checks.append((storage.expectedActorID, storage.actualActorID, storage.actorName))
        }
        if let expected = checks.first(where: { $0.0 != $0.1 }) {
            throw SkeinError.actorIsolationMismatch(
                type: binding.key.typeName, qualifier: binding.key.qualifier?.description,
                expected: expected.2, actual: expected.1.map { String(describing: $0) }
            )
        }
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

/// Disposes a resolved service using its binding's disposer.
///
/// - Parameters:
///   - value: The resolved service to dispose.
///   - disposer: The disposer to invoke, or `nil` when no disposal is required.
package func dispose(_ value: Any, using disposer: BindingDisposer?) async {
    let boxed = UncheckedProviderValue(value: value)
    switch disposer {
        case let .mainActor(callback): await callback(boxed)
        case let .nonisolated(callback): await callback(boxed)
        case let .customActor(storage): await storage.invoke(boxed)
        case nil: break
    }
}
