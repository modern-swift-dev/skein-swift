/// Errors produced by the Skein container itself. Resolution APIs expose these
/// as the `underlying` cause of a ``SkeinResolutionError``.
public enum SkeinError: Error, Equatable, Sendable {
    /// The global Skein application has not been started.
    case notStarted
    /// The global Skein application has already been started.
    case alreadyStarted
    /// More than one binding was registered for the same type and qualifier.
    case duplicateBinding(type: String, qualifier: String?)
    /// No binding matches the requested type and qualifier.
    case missingBinding(type: String, qualifier: String?)
    /// A binding cannot be resolved from the requested isolation domain.
    ///
    /// Also thrown when a caller requires a `Sendable` service that a MainActor binding declared
    /// without `Sendable`, or passes arguments that are not `Sendable` to a nonisolated binding.
    case bindingIsolationMismatch(type: String, qualifier: String?, required: String, actual: String)
    /// The provider or disposer of a custom-actor binding is not isolated to the declared actor.
    ///
    /// `actual` names the actor the closure is isolated to, or says that it is nonisolated, and tells
    /// whether the closure is the provider or the disposer.
    case actorIsolationMismatch(type: String, qualifier: String?, expected: String, actual: String?)
    /// An assisted binding was declared as an eager application root.
    case eagerAssistedRoot(type: String, qualifier: String?)
    /// A scoped binding was declared as an eager root.
    ///
    /// No scope exists during startup, so a scope root can only be structural:
    /// declare it with `.root(.structural)` or `.root()`. Thrown when the application is constructed.
    ///
    /// - Parameters:
    ///   - type: The fully qualified name of the scoped service type.
    ///   - qualifier: The qualifier description, or `nil` for an unqualified binding.
    case eagerScopedRoot(type: String, qualifier: String?)
    /// Resolution encountered a dependency cycle along the supplied path.
    case circularDependency(path: [String])
    /// A provider returned a value whose type differs from the registered service type.
    case resolvedTypeMismatch(expected: String, actual: String)
    /// The application was used after it began closing or had closed.
    case applicationClosed
    /// A scope with the same kind and identifier is already active.
    case duplicateScope(scope: String, id: String)
    /// The scope was used after it began closing or had closed.
    case scopeClosed(scope: String, id: String)
}
