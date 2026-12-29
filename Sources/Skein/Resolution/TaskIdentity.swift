/// Identifies a task while it is running.
///
/// Task-local values are inherited by every task started from the current one. Recording the task
/// that set a value tells that task apart from the ones that merely inherited it.
///
/// An identity may be reused once its task has finished, so only compare identities of tasks that
/// are known to be still running.
package struct TaskIdentity: Hashable, Sendable {
    private let value: Int

    /// The identity of the task running the caller, or `nil` outside a task.
    package static var current: Self? {
        withUnsafeCurrentTask { task in task.map { Self(value: $0.hashValue) } }
    }
}
