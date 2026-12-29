/// Assisted arguments supplied at resolution time, erased together with their static type.
///
/// The static type selects the assisted binding. Erasing it at the entry point keeps
/// resolution of non-assisted bindings from instantiating generic `Optional` metadata on every call.
package struct AssistedArguments {
    /// The caller-supplied arguments.
    package let value: Any

    /// The static type of ``value``, which forms part of the binding key.
    package let type: Any.Type

    private let isStaticallySendable: Bool

    /// Whether a provider that requires `Sendable` arguments may receive ``value``.
    package var isSendable: Bool {
        isStaticallySendable || TypeSendability.isSettledByIdentity(of: type)
    }

    /// Erases assisted arguments with their static type.
    ///
    /// - Parameter value: The arguments passed to the assisted provider.
    package init<Arguments>(_ value: Arguments) {
        self.value = value
        type = Arguments.self
        isStaticallySendable = false
    }

    /// Erases sendable assisted arguments with their static type.
    ///
    /// - Parameter value: The arguments passed to the assisted provider.
    package init<Arguments: Sendable>(_ value: Arguments) {
        self.value = value
        type = Arguments.self
        isStaticallySendable = true
    }
}
