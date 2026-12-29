import Foundation

/// Lets one thread at a time create each synchronous single or scoped service, without holding any
/// lock while its provider runs.
///
/// A thread *claims* a binding in an application or scope before running its provider, and releases
/// the claim once the service is cached. Another thread that needs the same binding meanwhile waits
/// for the claim; threads creating other bindings are not affected. A wait that would close a cycle
/// between threads, each waiting for a binding another one is creating, throws
/// ``SkeinError/circularDependency(path:)`` instead of deadlocking. Cycles within one thread are
/// reported earlier by the task-local resolution trace.
///
/// The gate also counts the creations in progress in each application or scope, so that closing
/// can await them before disposing of what they created.
///
/// `@unchecked Sendable` is required because claims are made and released on many threads. Every
/// stored property is guarded by `condition`. `SynchronousCreationTests` and `LockOrderTests`
/// exercise these paths.
package final class SynchronousCreationGate: @unchecked Sendable {
    /// A binding in a given application or scope.
    private struct Slot: Hashable {
        let context: OwnerIdentity
        let key: BindingKey
    }

    /// A blocked thread.
    private struct BlockedThread {
        /// The binding it waits for.
        let slot: Slot
        /// The bindings it is resolving, outermost first, ending with `slot`.
        let path: [ResolutionTraceEntry]
    }

    private let condition = NSCondition()
    /// The thread creating each claimed binding.
    private var owners: [Slot: ThreadIdentity] = [:]
    private var waiting: [ThreadIdentity: BlockedThread] = [:]
    /// The number of claims held in each application or scope.
    private var activeCreations: [OwnerIdentity: Int] = [:]
    private var idleWaiters: [OwnerIdentity: [CheckedContinuation<Void, Never>]] = [:]

    /// Creates a gate with no claims.
    package init() {}

    /// Runs `create` while this thread holds the claim on a binding, waiting for another thread's claim first.
    ///
    /// Claim before checking whether the owner is still active, so that closing, which waits for
    /// ``waitUntilIdle(in:)``, either sees this creation or is seen by that check.
    ///
    /// - Parameters:
    ///   - key: The key of the binding being created.
    ///   - context: The identity of the application or scope that caches the service.
    ///   - create: Re-checks the cache, then creates and caches the service.
    /// - Returns: The result of `create`.
    /// - Throws: ``SkeinError/circularDependency(path:)`` when waiting would deadlock, or the error
    ///   thrown by `create`.
    package func withExclusiveCreation<Result>(
        of key: BindingKey,
        in context: OwnerIdentity,
        _ create: () throws -> Result
    ) throws -> Result {
        let slot = Slot(context: context, key: key)
        try claim(slot)
        defer { release(slot) }
        return try create()
    }

    /// Waits until no creation is in progress in an application or scope.
    ///
    /// Call it once the owner has begun closing, so that no new creation can pass its activity check.
    ///
    /// - Parameter context: The identity of the application or scope.
    package func waitUntilIdle(in context: OwnerIdentity) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            condition.lock()
            guard activeCreations[context] != nil else {
                condition.unlock()
                continuation.resume()
                return
            }
            idleWaiters[context, default: []].append(continuation)
            condition.unlock()
        }
    }

    private func claim(_ slot: Slot) throws {
        let thread = ThreadIdentity.current
        condition.lock()
        defer { condition.unlock() }
        while let owner = owners[slot] {
            let blocked = BlockedThread(slot: slot, path: ResolutionContext.trace?.entries ?? [])
            if let cycle = waitCycle(owner: owner, closedBy: thread, blocked) {
                throw SkeinError.circularDependency(path: cycle.map(\.description))
            }
            waiting[thread] = blocked
            condition.wait()
            waiting[thread] = nil
        }
        owners[slot] = thread
        activeCreations[slot.context, default: 0] += 1
    }

    private func release(_ slot: Slot) {
        condition.lock()
        owners[slot] = nil
        var idle: [CheckedContinuation<Void, Never>] = []
        if let count = activeCreations[slot.context], count > 1 {
            activeCreations[slot.context] = count - 1
        } else {
            activeCreations[slot.context] = nil
            idle = idleWaiters.removeValue(forKey: slot.context) ?? []
        }
        condition.broadcast()
        condition.unlock()
        for continuation in idle {
            continuation.resume()
        }
    }

    /// Follows the chain of threads waiting for each other's bindings, starting with `owner`.
    ///
    /// - Parameters:
    ///   - owner: The thread creating the binding that `thread` needs.
    ///   - thread: The thread that is about to wait.
    ///   - blocked: What `thread` is about to wait for.
    /// - Returns: Every binding along the loop, starting and ending with the one that `thread` needs,
    ///   when the chain leads back to `thread`; otherwise `nil`.
    private func waitCycle(
        owner: ThreadIdentity, closedBy thread: ThreadIdentity, _ blocked: BlockedThread
    ) -> [BindingKey]? {
        var path: [BindingKey] = []
        var needed = blocked.slot
        var current = owner
        // Every earlier wait checked for a cycle, so the chain ends; the bound is a safeguard.
        for _ in 0 ... owners.count {
            guard let next = current == thread ? blocked : waiting[current] else {
                return nil
            }
            // How the thread that creates `needed` got from there to the binding it waits for.
            path += next.path
                .drop { $0.key != needed.key || $0.context != needed.context }
                .dropLast()
                .map(\.key)
            if current == thread {
                return path + [blocked.slot.key]
            }
            needed = next.slot
            guard let nextOwner = owners[needed] else {
                return nil
            }
            current = nextOwner
        }
        return nil
    }
}
