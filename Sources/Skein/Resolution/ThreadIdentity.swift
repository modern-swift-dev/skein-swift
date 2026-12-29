import Foundation

/// Identifies a thread while it runs a synchronous provider.
package struct ThreadIdentity: Hashable, Sendable {
    private let rawValue: UInt

    /// The identity of the thread running the caller.
    package static var current: Self {
        #if canImport(Darwin)
            Self(rawValue: UInt(bitPattern: pthread_self()))
        #else
            Self(rawValue: UInt(pthread_self()))
        #endif
    }
}
