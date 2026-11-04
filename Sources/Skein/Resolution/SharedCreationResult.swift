import Foundation

/// The result of a shared asynchronous creation, delivered to every task waiting for it.
///
/// The creating task calls ``complete(with:)`` once. A waiter that is cancelled stops waiting at
/// once and throws `CancellationError`, without cancelling the creation and without leaving work
/// behind: its continuation is removed and no forwarding task is needed.
///
/// `@unchecked Sendable` is required because the creating task, waiting tasks and cancellation
/// handlers access the state from different threads. Every stored property is guarded by `lock`,
/// and each continuation is removed from `waiters` before it is resumed, so it is resumed exactly
/// once. `SharedCreationResultTests` and `WaiterCancellationTests` exercise these races.
package final class SharedCreationResult<Success: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Success, Error>?
    private var waiters: [UInt64: CheckedContinuation<Result<Success, Error>, Error>] = [:]
    private var nextWaiterID: UInt64 = 0

    /// Creates a result that no creation has completed yet.
    package init() {}

    /// Publishes the creation's result and resumes every waiting task with it.
    ///
    /// - Parameter result: The value the creation produced, or the error it threw.
    package func complete(with result: Result<Success, Error>) {
        let waiting = lock.withLock {
            self.result = result
            defer { waiters.removeAll() }
            return Array(waiters.values)
        }
        for continuation in waiting {
            continuation.resume(returning: result)
        }
    }

    /// Waits for the creation's result, but stops waiting as soon as the calling task is cancelled.
    ///
    /// Cancellation is checked first, so a cancelled caller throws even when the result is already available.
    ///
    /// - Returns: The creation's result, including any error the creation threw.
    /// - Throws: `CancellationError` when the calling task is cancelled before the result is delivered.
    package func value() async throws -> Result<Success, Error> {
        let id = lock.withLock {
            nextWaiterID += 1
            return nextWaiterID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<Result<Success, Error>, Error>? = lock.withLock {
                    // Checked under the lock: a cancellation handler that already ran found no
                    // continuation to resume, so this caller must not be parked.
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if let result {
                        return .success(result)
                    }
                    waiters[id] = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
    }
}
