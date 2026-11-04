/// An immutable path of the bindings being resolved, stored innermost first.
///
/// Entering a nested resolution allocates one node that shares the enclosing path, so nested
/// resolution no longer copies the whole path at every level.
package final class ResolutionTrace: Sendable {
    /// The innermost binding being resolved.
    package let entry: ResolutionTraceEntry

    /// The path enclosing ``entry``, or `nil` for the outermost resolution.
    package let parent: ResolutionTrace?

    /// Creates a path that resolves `entry` inside `parent`.
    ///
    /// - Parameters:
    ///   - entry: The binding entering resolution.
    ///   - parent: The enclosing path, or `nil` for the outermost resolution.
    package init(entry: ResolutionTraceEntry, parent: ResolutionTrace?) {
        self.entry = entry
        self.parent = parent
    }

    /// The entries of the path, outermost first.
    package var entries: [ResolutionTraceEntry] {
        var result: [ResolutionTraceEntry] = []
        var node: ResolutionTrace? = self
        while let current = node {
            result.append(current.entry)
            node = current.parent
        }
        return result.reversed()
    }

    /// Finds the part of the path that would repeat if `key` were resolved again in `context`.
    ///
    /// - Parameters:
    ///   - key: The key about to be resolved.
    ///   - context: The identity of the container or scope about to resolve it.
    /// - Returns: The entries from the frame already resolving `key` in `context` through the
    ///   innermost frame, outermost first, or `nil` when resolving `key` would not form a cycle.
    package func cycle(resolving key: BindingKey, in context: ObjectIdentifier) -> [ResolutionTraceEntry]? {
        var node: ResolutionTrace? = self
        while let current = node {
            if current.entry.context == context, current.entry.key == key {
                return Array(entries.drop { $0.context != context || $0.key != key })
            }
            node = current.parent
        }
        return nil
    }
}
