/// The services an application or scope has created, in creation order, until it closes and disposes them.
///
/// Guarded by its owner's lock, like the rest of the owner's state: call every method under that lock.
/// `@unchecked Sendable` is required because creation tasks record services from other threads, always
/// under the owner's lock.
package final class CompletedInstances: @unchecked Sendable {
    private var instances: [Container.CachedInstance] = []

    /// Creates an empty record.
    package init() {}

    /// Records a created service. Call under the owner's lock.
    ///
    /// - Parameter instance: The created service and its disposer.
    package func append(_ instance: Container.CachedInstance) {
        instances.append(instance)
    }

    /// Removes and returns every recorded service, in creation order. Call under the owner's lock.
    ///
    /// - Returns: The recorded services, oldest first.
    package func removeAll() -> [Container.CachedInstance] {
        defer { instances.removeAll() }
        return instances
    }
}
