/// Stores a provider and the custom actor identity it must use.
package struct ActorProviderStorage: Sendable {
    /// The declared actor, and the closure's own.
    package let actor: ActorIdentity
    /// Invokes the provider with a resolver.
    package let invoke: @Sendable (any Resolver) async throws -> UncheckedProviderValue
}
