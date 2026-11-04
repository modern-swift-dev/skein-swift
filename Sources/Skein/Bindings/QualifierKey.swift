/// A type-erased, hashable qualifier identity.
///
/// A final class rather than a struct so that copying or comparing an optional qualifier inside
/// ``BindingKey`` costs a reference count instead of copying an `AnyHashable` existential on every
/// lookup. Its stored properties are immutable.
package final class QualifierKey: Hashable, @unchecked Sendable {
    private let qualifierType: Any.Type

    /// The concrete qualifier type identity.
    package var type: ObjectIdentifier {
        ObjectIdentifier(qualifierType)
    }

    /// The concrete qualifier type name used in diagnostics.
    package var typeName: String {
        String(reflecting: qualifierType)
    }

    /// The type-erased qualifier value.
    package let value: AnyHashable

    /// Creates a key from a qualifier value.
    ///
    /// - Parameter qualifier: The qualifier to erase.
    package init(_ qualifier: any SkeinQualifier) {
        qualifierType = Swift.type(of: qualifier)
        value = AnyHashable(qualifier)
    }

    /// Compares the concrete qualifier type and value.
    package static func == (lhs: QualifierKey, rhs: QualifierKey) -> Bool {
        lhs.type == rhs.type && lhs.value == rhs.value
    }

    /// Hashes the concrete qualifier type and value.
    ///
    /// - Parameter hasher: The hasher receiving the qualifier identity.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(value)
    }

    /// A diagnostic description containing the qualifier type and value.
    package var description: String {
        "\(typeName).\(String(describing: value))"
    }
}
