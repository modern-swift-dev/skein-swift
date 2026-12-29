import Foundation

/// Work that finishes some time later and that other work can wait for.
package enum WaitNode: Hashable, Sendable {
    /// A custom-actor provider run.
    case creation(AsyncCreationIdentity)
    /// The disposal of an application or scope, which waits for the providers running there.
    case closing(OwnerIdentity)
    /// A validated startup of the process-wide application, which waits for its eager roots.
    case startup(UUID)

    /// A diagnostic description, used in the path of a reported cycle.
    package var description: String {
        switch self {
            case let .creation(identity): identity.key.description
            case .closing: "disposal of an application or scope"
            case .startup: "validated startup"
        }
    }
}
