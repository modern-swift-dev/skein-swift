/// Type-erased storage for a scope managed by a container.
package protocol ScopeStorage: AnyObject, Sendable {
    /// Identifies the scope in task-local state and creation claims.
    var owner: OwnerIdentity { get }

    /// Closes the scope and disposes its completed instances in an idempotent operation.
    func close() async

    /// Stops accepting resolutions and starts disposal, unless closing has already begun.
    ///
    /// - Returns: The disposal task, or `nil` once disposal has finished.
    func beginClosing() -> Task<Void, Never>?

    /// Cancels the custom-actor creations in progress, without closing the scope yet.
    func cancelCreations()

    /// Disposes of everything the scope owns. The disposal task calls it once.
    ///
    /// - Parameter creations: The custom-actor creations that were in progress when closing began.
    func disposeAll(_ creations: [Task<UncheckedProviderValue, Error>]) async
}
