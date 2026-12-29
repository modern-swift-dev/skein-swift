#if canImport(SwiftUI)
    import Skein
    import SwiftUI

    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *) public extension SkeinStateObject {
        /// Configures this property to resolve an assisted binding from the surrounding Skein application, naming the argument type.
        ///
        /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
        /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
        /// binding registered for it. Otherwise this behaves like `resolving(arguments:qualifier:)`.
        ///
        /// - Parameters:
        ///   - arguments: The assisted arguments passed to the registered provider.
        ///   - argumentType: The argument type the binding was registered with.
        ///   - qualifier: An optional qualifier selecting a specific binding.
        /// - Returns: A property-wrapper value configured for deferred resolution.
        static func resolving<Arguments>(
            arguments: Arguments,
            as argumentType: Arguments.Type,
            qualifier: any SkeinQualifier? = nil
        ) -> Self {
            .resolving(arguments: arguments, qualifier: qualifier)
        }

        /// Configures this property to resolve an assisted binding from the surrounding Skein application, naming the argument type.
        ///
        /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
        /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
        /// binding registered for it. Otherwise this behaves like `resolving(arguments:qualifier:)`.
        ///
        /// Nonisolated bindings accept only arguments passed this way.
        ///
        /// - Parameters:
        ///   - arguments: The assisted arguments passed to the registered provider.
        ///   - argumentType: The argument type the binding was registered with.
        ///   - qualifier: An optional qualifier selecting a specific binding.
        /// - Returns: A property-wrapper value configured for deferred resolution.
        static func resolving<Arguments: Sendable>(
            arguments: Arguments,
            as argumentType: Arguments.Type,
            qualifier: any SkeinQualifier? = nil
        ) -> Self {
            .resolving(arguments: arguments, qualifier: qualifier)
        }

        /// Configures this property to resolve an assisted binding from the nearest view-owned scope of a kind, naming the argument type.
        ///
        /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
        /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
        /// binding registered for it. Otherwise this behaves like `resolving(in:arguments:qualifier:)`.
        ///
        /// - Parameters:
        ///   - kind: The scope kind to resolve from.
        ///   - arguments: The assisted arguments passed to the registered provider.
        ///   - argumentType: The argument type the binding was registered with.
        ///   - qualifier: An optional qualifier selecting a specific binding.
        /// - Returns: A property-wrapper value configured for deferred resolution.
        static func resolving<Arguments>(
            in kind: (some SkeinScope).Type,
            arguments: Arguments,
            as argumentType: Arguments.Type,
            qualifier: any SkeinQualifier? = nil
        ) -> Self {
            .resolving(in: kind, arguments: arguments, qualifier: qualifier)
        }

        /// Configures this property to resolve an assisted binding from the nearest view-owned scope of a kind, naming the argument type.
        ///
        /// Swift passes an `any P` value to a generic parameter as its concrete type, which selects the
        /// binding for that type. Name the protocol, for example `as: (any Session).self`, to select the
        /// binding registered for it. Otherwise this behaves like `resolving(in:arguments:qualifier:)`.
        ///
        /// Nonisolated bindings accept only arguments passed this way.
        ///
        /// - Parameters:
        ///   - kind: The scope kind to resolve from.
        ///   - arguments: The assisted arguments passed to the registered provider.
        ///   - argumentType: The argument type the binding was registered with.
        ///   - qualifier: An optional qualifier selecting a specific binding.
        /// - Returns: A property-wrapper value configured for deferred resolution.
        static func resolving<Arguments: Sendable>(
            in kind: (some SkeinScope).Type,
            arguments: Arguments,
            as argumentType: Arguments.Type,
            qualifier: any SkeinQualifier? = nil
        ) -> Self {
            .resolving(in: kind, arguments: arguments, qualifier: qualifier)
        }
    }
#endif
