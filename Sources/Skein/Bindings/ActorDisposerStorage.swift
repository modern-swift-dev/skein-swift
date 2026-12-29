/// Stores a disposer and the custom actor identity it must use.
package struct ActorDisposerStorage: Sendable {
    /// The declared actor, and the closure's own.
    package let actor: ActorIdentity
    /// Invokes the disposer with a type-erased service value.
    package let invoke: @Sendable (UncheckedProviderValue) async -> Void
}
