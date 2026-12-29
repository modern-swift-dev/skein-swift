/// Decides what a type's runtime identity says about its `Sendable` conformance.
///
/// `Sendable` leaves no trace at run time: `any P` and `any P & Sendable` are one type, so a caller
/// that names one can select a binding registered as the other.
enum TypeSendability {
    /// Whether every use of the type under this identity has the same `Sendable` conformance.
    ///
    /// This holds for a concrete type without generic arguments. A caller that compiled a `Sendable`
    /// requirement for it proves that the type is Sendable wherever it is used. It does not hold for
    /// protocol types, nor for tuples and generic types, which may contain them.
    ///
    /// - Parameter type: The type to inspect.
    /// - Returns: `true` when a `Sendable` requirement satisfied elsewhere applies to `type` too.
    static func isSettledByIdentity(of type: Any.Type) -> Bool {
        // The metatype of a protocol type is described as `P.Protocol`, that of a concrete type as
        // `C.Type`. The descriptions of tuples and functions contain "(". The full name of a generic
        // type contains "<", also when only an enclosing type is generic.
        let metatype = String(describing: Swift.type(of: type))
        return !metatype.hasSuffix(".Protocol") && !metatype.contains(".Protocol.")
            && !metatype.contains("(") && !String(reflecting: type).contains("<")
    }
}
