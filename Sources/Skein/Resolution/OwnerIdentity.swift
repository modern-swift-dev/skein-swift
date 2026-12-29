import Foundation

/// Identifies an application or scope for as long as anything may still refer to it.
///
/// Task-local state can outlive the owner it describes: a `Task {}` started by a provider or
/// disposer keeps a copy. A memory address would then be given to a new, unrelated owner, so each
/// owner receives a unique value instead.
package struct OwnerIdentity: Hashable, Sendable {
    private let value = UUID()

    /// Creates an identity that no other owner has or will have.
    package init() {}
}
