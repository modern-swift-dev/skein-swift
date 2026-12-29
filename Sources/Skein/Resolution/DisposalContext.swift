/// Tracks the applications and scopes whose disposers the current task is running.
package enum DisposalContext {
    /// The owners being disposed, with the task that disposes each of them.
    @TaskLocal private static var disposing: [OwnerIdentity: TaskIdentity] = [:]

    /// Whether the current task itself is disposing of an owner.
    ///
    /// A task started by one of the owner's disposers is not: it can wait for the disposal to finish.
    ///
    /// - Parameter owner: The application or scope.
    /// - Returns: `true` when waiting for the owner's disposal would wait for the current task.
    package static func isDisposing(_ owner: OwnerIdentity) -> Bool {
        guard let task = disposing[owner] else {
            return false
        }
        // The recorded task is alive while the owner is being disposed. Afterwards the owner is
        // closed, and closing it again returns at once whatever this answers.
        return task == TaskIdentity.current
    }

    /// Runs an owner's disposal in the current task.
    ///
    /// - Parameters:
    ///   - owner: The application or scope being disposed.
    ///   - dispose: Runs the owner's disposers.
    package static func disposing(_ owner: OwnerIdentity, _ dispose: () async -> Void) async {
        var owners = disposing
        owners[owner] = TaskIdentity.current
        await $disposing.withValue(owners) { await dispose() }
    }
}
