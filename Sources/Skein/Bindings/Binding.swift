/// A dependency registration created by one of Skein's registration functions.
public struct Binding {
    /// The immutable fields of a binding, boxed so that copying a binding retains one reference.
    ///
    /// Resolution copies bindings on every lookup, so a single box keeps that copy cheap.
    private final class Storage {
        let key: BindingKey
        let lifetime: BindingLifetime
        let isolation: BindingIsolation
        let provider: BindingProvider
        let disposer: BindingDisposer?
        let source: SkeinSourceLocation
        let dependencies: [BindingDependency]?
        let rootPolicy: RootPolicy?
        let rootSource: SkeinSourceLocation?
        let isServiceSendable: Bool

        init(
            key: BindingKey,
            lifetime: BindingLifetime,
            isolation: BindingIsolation,
            provider: BindingProvider,
            disposer: BindingDisposer?,
            source: SkeinSourceLocation,
            dependencies: [BindingDependency]?,
            rootPolicy: RootPolicy?,
            rootSource: SkeinSourceLocation?,
            isServiceSendable: Bool
        ) {
            self.key = key
            self.lifetime = lifetime
            self.isolation = isolation
            self.provider = provider
            self.disposer = disposer
            self.source = source
            self.dependencies = dependencies
            self.rootPolicy = rootPolicy
            self.rootSource = rootSource
            self.isServiceSendable = isServiceSendable
        }
    }

    private let storage: Storage

    /// The lookup key for the registered service.
    package var key: BindingKey {
        storage.key
    }

    /// The caching lifetime of the service.
    package var lifetime: BindingLifetime {
        storage.lifetime
    }

    /// The isolation on which the provider executes.
    package var isolation: BindingIsolation {
        storage.isolation
    }

    /// The type-erased provider callback.
    package var provider: BindingProvider {
        storage.provider
    }

    /// The optional type-erased disposal callback.
    package var disposer: BindingDisposer? {
        storage.disposer
    }

    /// The source location of the registration.
    package var source: SkeinSourceLocation {
        storage.source
    }

    /// `nil` means opaque; an empty array means a known leaf.
    package var dependencies: [BindingDependency]? {
        storage.dependencies
    }

    /// The validation policy when this binding is an application root.
    package var rootPolicy: RootPolicy? {
        storage.rootPolicy
    }

    /// The source location at which this binding was declared a root.
    package var rootSource: SkeinSourceLocation? {
        storage.rootSource
    }

    /// Whether a caller that requires a `Sendable` service may receive this one.
    ///
    /// Always `true` for nonisolated and custom-actor bindings, whose registrations require `Sendable`.
    package var isServiceSendable: Bool {
        storage.isServiceSendable
    }

    /// Creates a dependency binding.
    ///
    /// - Parameters:
    ///   - key: The lookup key for the service.
    ///   - lifetime: The caching lifetime of the service.
    ///   - isolation: The isolation on which the provider executes.
    ///   - provider: The type-erased provider callback.
    ///   - disposer: The optional disposal callback.
    ///   - source: The source location of the registration.
    ///   - dependencies: The known dependency edges, or `nil` for an opaque provider.
    ///   - rootPolicy: The validation policy when the binding is a root.
    ///   - rootSource: The source location at which the binding was declared a root.
    ///   - isServiceSendable: Whether the registration required the service type to be `Sendable`.
    package init(
        key: BindingKey,
        lifetime: BindingLifetime,
        isolation: BindingIsolation,
        provider: BindingProvider,
        disposer: BindingDisposer? = nil,
        source: SkeinSourceLocation = .init(fileID: "<unknown>", line: 0),
        dependencies: [BindingDependency]? = nil,
        rootPolicy: RootPolicy? = nil,
        rootSource: SkeinSourceLocation? = nil,
        isServiceSendable: Bool = false
    ) {
        storage = Storage(
            key: key,
            lifetime: lifetime,
            isolation: isolation,
            provider: provider,
            disposer: disposer,
            source: source,
            dependencies: dependencies,
            rootPolicy: rootPolicy,
            rootSource: rootSource,
            isServiceSendable: isServiceSendable || isolation != .mainActor || key.isServiceSendabilitySettled
        )
    }

    /// Declares this binding as a structural or eager root.
    ///
    /// Single and factory bindings may be structural or eager roots. A scoped binding may be a
    /// structural *scope root*, validated from the point of view of its scope kind. Declaring a
    /// scoped binding as an eager root makes application construction throw
    /// ``SkeinError/eagerScopedRoot(type:qualifier:)``, because no scope exists at startup.
    ///
    /// - Parameters:
    ///   - policy: The validation policy to apply to the root.
    ///   - fileID: The source file containing the declaration.
    ///   - line: The source line containing the declaration.
    /// - Returns: A copy of the binding marked as an application root.
    public func root(
        _ policy: RootPolicy = .structural,
        fileID: String = #fileID,
        line: UInt = #line
    ) -> Binding {
        Binding(
            key: key,
            lifetime: lifetime,
            isolation: isolation,
            provider: provider,
            disposer: disposer,
            source: source,
            dependencies: dependencies,
            rootPolicy: policy,
            rootSource: .init(fileID: fileID, line: line),
            isServiceSendable: isServiceSendable
        )
    }
}
