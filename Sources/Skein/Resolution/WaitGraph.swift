import Foundation

/// Records which work waits for which, so that a wait that would never end is refused.
///
/// The graph is shared by the whole process because work in one application can wait for another one:
/// a disposer may close a different application, for example. Checking for a cycle and recording the
/// wait happen under one lock, so two tasks cannot each start the wait that completes the other's cycle.
///
/// `@unchecked Sendable` is required because creations, disposals and their callers use the graph from
/// different threads. Every stored property is guarded by `lock`, which is a leaf: nothing else is
/// locked and no client code runs while it is held.
package final class WaitGraph: @unchecked Sendable {
    /// One recorded wait. Concurrent waits between the same two nodes are recorded separately, so that
    /// ending one of them leaves the others in place.
    package struct Wait: Sendable {
        fileprivate let id: UInt64
        fileprivate let sources: [WaitNode]
    }

    /// The graph of the process.
    package static let shared = WaitGraph()

    private let lock = NSLock()
    /// The targets that each node waits for, by wait.
    private var targets: [WaitNode: [UInt64: WaitNode]] = [:]
    private var nextID: UInt64 = 0

    /// The number of recorded waits. Tests use it to find records left behind.
    package var count: Int {
        lock.withLock { targets.values.reduce(0) { $0 + $1.count } }
    }

    /// Records that the running code is about to wait for `target`.
    ///
    /// The work that encloses the running code cannot finish during the wait, so it waits too.
    ///
    /// - Parameter target: The work to wait for.
    /// - Returns: The recorded wait, to end with ``end(_:)``.
    /// - Throws: ``WaitCycle`` when `target` itself waits for the enclosing work.
    package func begin(waitingFor target: WaitNode) throws(WaitCycle) -> Wait {
        let sources = WaitContext.enclosing
        lock.lock()
        defer { lock.unlock() }
        for source in sources {
            if let path = path(from: target, to: source) {
                throw WaitCycle(path: [source] + path)
            }
        }
        return record(sources, waitFor: target)
    }

    /// Records that the running code will wait for work that has not started yet.
    ///
    /// Record it before starting the work: otherwise the work could start waiting for the running code
    /// first, and neither would see the other.
    ///
    /// - Parameter target: The new work. It waits for nothing yet, so this cannot complete a cycle.
    /// - Returns: The recorded wait, to end with ``end(_:)``.
    package func begin(waitingForNew target: WaitNode) -> Wait {
        let sources = WaitContext.enclosing
        return lock.withLock { record(sources, waitFor: target) }
    }

    /// Records that `source` must wait for `target` whenever it runs, without checking for a cycle.
    ///
    /// - Parameters:
    ///   - source: The work that cannot finish before `target`.
    ///   - target: Work that has just been created. It waits for nothing yet, so this cannot complete a cycle.
    /// - Returns: The recorded wait, to end with ``end(_:)``.
    package func link(_ source: WaitNode, to target: WaitNode) -> Wait {
        lock.withLock { record([source], waitFor: target) }
    }

    /// Removes a recorded wait.
    ///
    /// - Parameter wait: The wait that has ended.
    package func end(_ wait: Wait) {
        lock.withLock {
            for source in wait.sources {
                targets[source]?.removeValue(forKey: wait.id)
                if targets[source]?.isEmpty == true {
                    targets.removeValue(forKey: source)
                }
            }
        }
    }

    /// Forgets what a node waits for, because it has finished.
    ///
    /// - Parameter node: The finished work.
    package func finish(_ node: WaitNode) {
        lock.withLock { _ = targets.removeValue(forKey: node) }
    }

    private func record(_ sources: [WaitNode], waitFor target: WaitNode) -> Wait {
        let id = nextID
        nextID += 1
        for source in sources {
            targets[source, default: [:]][id] = target
        }
        return Wait(id: id, sources: sources)
    }

    private func path(from start: WaitNode, to goal: WaitNode) -> [WaitNode]? {
        var visited: Set<WaitNode> = []
        func search(_ current: WaitNode) -> [WaitNode]? {
            if current == goal {
                return [current]
            }
            guard visited.insert(current).inserted else {
                return nil
            }
            for next in targets[current, default: [:]].values {
                if let suffix = search(next) {
                    return [current] + suffix
                }
            }
            return nil
        }
        return search(start)
    }
}
