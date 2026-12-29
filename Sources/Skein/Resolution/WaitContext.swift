/// The work that cannot finish before the running code does.
package enum WaitContext {
    private struct Work {
        let node: WaitNode
        /// The task performing the work. A task started from it inherits this value but is separate work.
        let task: TaskIdentity?
    }

    @TaskLocal private static var work: Work?

    /// The work that encloses the running code.
    ///
    /// This is the custom-actor provider the code runs in, if any, and the disposal or startup that the
    /// current task performs. Work further out needs no mention: it is recorded as waiting for these.
    package static var enclosing: [WaitNode] {
        var nodes: [WaitNode] = []
        if let creation = ResolutionContext.trace?.creation {
            nodes.append(.creation(creation))
        }
        if let work, work.task == TaskIdentity.current {
            nodes.append(work.node)
        }
        return nodes
    }

    /// Performs a disposal or startup in the current task, which must have been started for it.
    ///
    /// The work is independent of the code that started it, so it does not inherit its resolution path.
    ///
    /// - Parameters:
    ///   - node: The work to perform.
    ///   - operation: Performs the work.
    /// - Returns: The result of `operation`.
    /// - Throws: The error thrown by `operation`.
    package nonisolated(nonsending) static func perform<Result>(
        _ node: WaitNode,
        _ operation: () async throws -> Result
    ) async rethrows -> Result {
        defer { WaitGraph.shared.finish(node) }
        return try await $work.withValue(Work(node: node, task: TaskIdentity.current)) {
            try await ResolutionContext.$trace.withValue(nil) { try await operation() }
        }
    }
}
