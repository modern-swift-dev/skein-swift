/// The caching lifetime of a binding.
package enum BindingLifetime: Sendable {
    /// One value shared by the application.
    case single
    /// A new value for each resolution.
    case factory
    /// One value per instance of the identified scope type.
    case scoped(type: ObjectIdentifier, typeName: String)

    /// One value per instance of a scope kind.
    ///
    /// The kind is the static type, not the metatype's value: a subclass metatype passed as its
    /// superclass's means the superclass, because that is the kind of the scope that resolution uses.
    package static func scoped<Kind: SkeinScope>(in _: Kind.Type) -> Self {
        .scoped(type: ObjectIdentifier(Kind.self), typeName: String(reflecting: Kind.self))
    }

    /// Whether the lifetime can serve as an application-level root.
    package var isRoot: Bool {
        switch self {
            case .single,
                 .factory: true
            case .scoped: false
        }
    }
}
