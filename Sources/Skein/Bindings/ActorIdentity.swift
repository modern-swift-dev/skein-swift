/// The global actor a registration declares, and the one its closure is actually isolated to.
package struct ActorIdentity: Sendable {
    private let expectedID: ObjectIdentifier
    private let actualID: ObjectIdentifier?

    /// The type name of the declared actor.
    package let expectedName: String
    /// The type name of the closure's actor, or `nil` when the closure is not isolated.
    package let actualName: String?

    /// Whether the closure runs on the declared actor.
    package var matches: Bool {
        expectedID == actualID
    }

    /// Records a value registered for an actor, which has no closure of its own.
    ///
    /// - Parameter expected: The global actor named by the registration.
    package init<Expected: GlobalActor>(matching expected: Expected.Type) {
        self.init(expected: expected, actual: Expected.shared)
    }

    /// Records the actor of a closure.
    ///
    /// - Parameters:
    ///   - expected: The global actor named by the registration.
    ///   - actual: The closure's isolation.
    package init<Expected: GlobalActor>(expected _: Expected.Type, actual: any Actor?) {
        expectedID = ObjectIdentifier(Expected.shared)
        expectedName = String(reflecting: Expected.self)
        actualID = actual.map(ObjectIdentifier.init)
        actualName = actual.map { String(reflecting: type(of: $0)) }
    }
}
