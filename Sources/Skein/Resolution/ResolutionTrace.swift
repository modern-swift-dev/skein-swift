import Foundation

/// The path of the bindings being resolved, stored innermost first.
///
/// Entering a nested resolution allocates one node that shares the enclosing path, so nested
/// resolution does not copy the whole path at every level.
///
/// The path is task-local, so a `Task {}` started by a provider inherits it and can keep it after the
/// provider has returned. Each node therefore knows whether its provider still encloses the running
/// code. Nodes that do not are left out of the path; one further out may still enclose the code, such
/// as a custom-actor provider that called a finished factory and awaits the task the factory started.
///
/// - A synchronous provider encloses only code on its own thread, because it cannot wait for a task.
/// - A custom-actor provider encloses every task that inherited its path until it returns. Skein
///   cannot tell whether the provider awaits such a task, and assuming that it does reports a cycle
///   instead of waiting forever.
///
/// `@unchecked Sendable` is required because the provider's task finishes the node while tasks that
/// inherited it read it. `isFinished` is guarded by `lock` for a custom-actor provider. For a synchronous
/// one it is only used on the provider's own thread. Everything else is immutable.
/// `ProviderStartedTaskTests` exercises these paths.
package final class ResolutionTrace: @unchecked Sendable {
    /// The innermost binding being resolved.
    package let entry: ResolutionTraceEntry

    /// The path enclosing ``entry``, or `nil` for the outermost resolution.
    private let parent: ResolutionTrace?
    /// The thread running a synchronous provider, or `nil` for a custom-actor provider.
    private let thread: ThreadIdentity?
    /// `nil` for a synchronous provider, which spares factory resolution an allocation.
    private let lock: NSLock?
    private var isFinished = false

    /// Creates a path that resolves `entry` inside `parent`.
    ///
    /// - Parameters:
    ///   - entry: The binding entering resolution.
    ///   - parent: The enclosing path, or `nil` for the outermost resolution.
    ///   - thread: The thread running the binding's synchronous provider, or `nil` for a custom-actor provider.
    package init(entry: ResolutionTraceEntry, parent: ResolutionTrace?, thread: ThreadIdentity?) {
        self.entry = entry
        self.parent = parent
        self.thread = thread
        lock = thread == nil ? NSLock() : nil
    }

    /// Records that the provider has returned or thrown.
    package func finish() {
        lock?.lock()
        isFinished = true
        lock?.unlock()
    }

    /// The entries of the path that encloses the running code, outermost first.
    package var entries: [ResolutionTraceEntry] {
        enclosing.reversed().map(\.entry)
    }

    /// The path to report in an error raised by the running code, outermost first.
    ///
    /// Inside a shared creation it starts with that creation. Callers waiting for the creation reached
    /// it in different ways, so each of them prepends its own path.
    package var errorPath: [SkeinResolutionFrame] {
        var frames: [SkeinResolutionFrame] = []
        for node in enclosing {
            frames.append(node.entry.frame)
            if node.entry.isShared {
                break
            }
        }
        return frames.reversed()
    }

    /// The custom-actor creation whose provider encloses the running code, if any.
    package var creation: AsyncCreationIdentity? {
        enclosing.lazy.compactMap(\.entry.creation).first
    }

    /// Finds the part of the path that would repeat if `key` were resolved again in `context`.
    ///
    /// - Parameters:
    ///   - key: The key about to be resolved.
    ///   - context: The identity of the container or scope about to resolve it.
    /// - Returns: The entries from the frame already resolving `key` in `context` through the
    ///   innermost frame, outermost first, or `nil` when resolving `key` would not form a cycle.
    package func cycle(resolving key: BindingKey, in context: OwnerIdentity) -> [ResolutionTraceEntry]? {
        var path: [ResolutionTraceEntry] = []
        for node in enclosing {
            path.append(node.entry)
            if node.entry.context == context, node.entry.key == key {
                return path.reversed()
            }
        }
        return nil
    }

    /// The nodes whose providers enclose the running code, innermost first.
    private var enclosing: some Sequence<ResolutionTrace> {
        sequence(first: self, next: \.parent).lazy.filter(\.enclosesCurrentExecution)
    }

    private var enclosesCurrentExecution: Bool {
        if let thread {
            // Read only on the thread that writes it. If the system gave the identity of an exited
            // thread to this one, that thread's last write happened before this one started.
            return thread == .current && !isFinished
        }
        lock?.lock()
        defer { lock?.unlock() }
        return !isFinished
    }
}
