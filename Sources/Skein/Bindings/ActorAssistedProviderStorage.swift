/// Stores an assisted provider and the custom actor identity it must use.
package struct ActorAssistedProviderStorage: Sendable {
    /// The declared actor, and the closure's own.
    package let actor: ActorIdentity
    /// Invokes the provider with a resolver and type-erased assisted argument.
    package let invoke: @Sendable (any Resolver, UncheckedProviderValue) async throws -> UncheckedProviderValue
}
