/// A resolution failure augmented with the complete root-to-failure trace.
///
/// Provider errors are retained verbatim in ``underlying`` so callers can
/// continue to inspect or cast their domain-specific error.
public struct SkeinResolutionError: Error, @unchecked Sendable {
    /// The original provider or container error that caused resolution to fail.
    public let underlying: any Error
    /// The root-to-failure dependency path captured during resolution.
    public let path: [SkeinResolutionFrame]
    /// The argument types this service has assisted bindings for, when no binding matched the request.
    ///
    /// Compare them with the requested ``SkeinResolutionFrame/argumentType`` in the last frame of
    /// ``path``. When the binding was registered for a protocol, name that type with `as:`, as in
    /// `get(_:arguments:as:qualifier:)`. Empty when the service and qualifier
    /// have no assisted bindings, and for every other error.
    public let registeredArgumentTypes: [String]

    /// Creates a resolution error that preserves its cause and dependency path.
    ///
    /// - Parameters:
    ///   - underlying: The original provider or container error.
    ///   - path: The root-to-failure dependency path.
    public init(underlying: any Error, path: [SkeinResolutionFrame]) {
        self.init(underlying: underlying, path: path, registeredArgumentTypes: [])
    }

    package init(underlying: any Error, path: [SkeinResolutionFrame], registeredArgumentTypes: [String]) {
        self.underlying = underlying
        self.path = path
        self.registeredArgumentTypes = registeredArgumentTypes
    }

    /// Returns the error of a shared creation as seen by one of its callers.
    ///
    /// - Parameter trace: The caller's resolution path, or `nil` when it asked for the service directly.
    package func reached(through trace: ResolutionTrace?) -> SkeinResolutionError {
        SkeinResolutionError(
            underlying: underlying, path: (trace?.errorPath ?? []) + path, registeredArgumentTypes: registeredArgumentTypes
        )
    }
}
