/// Describes one binding in an active dependency-resolution path.
package struct ResolutionTraceEntry: @unchecked Sendable {
    /// The key of the binding being resolved.
    package let key: BindingKey

    /// The identity of the container or scope resolving the binding.
    package let context: OwnerIdentity

    /// The source location where the binding was registered, when available.
    package let source: SkeinSourceLocation?

    /// The shared custom-actor creation running the binding's provider, or `nil` for any other resolution.
    package var creation: AsyncCreationIdentity?

    /// Whether several callers can wait for this creation.
    ///
    /// The path of an error raised by a shared creation starts here, and each caller adds its own path to it.
    package var isShared = false

    /// The binding as shown in the path of a resolution error.
    package var frame: SkeinResolutionFrame {
        SkeinResolutionFrame(
            type: key.typeName,
            qualifier: key.qualifier?.description,
            argumentType: key.argumentTypeName,
            registration: source
        )
    }
}
