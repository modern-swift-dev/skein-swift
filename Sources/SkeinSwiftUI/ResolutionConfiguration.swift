#if canImport(SwiftUI)
    import Skein

    /// The inputs a resolving wrapper was configured with, captured for DEBUG diagnostics.
    ///
    /// In release builds the configuration is empty, so assisted arguments are never described.
    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *) struct ResolutionConfiguration: Equatable {
        #if DEBUG
            /// Where the wrapper's model comes from.
            enum Source: Equatable {
                case resolution
                case instance(ObjectIdentifier)
            }

            /// A comparable copy of a qualifier.
            struct QualifierSnapshot: Equatable {
                let type: ObjectIdentifier
                let value: AnyHashable

                init(_ qualifier: any SkeinQualifier) {
                    type = ObjectIdentifier(Swift.type(of: qualifier))
                    value = AnyHashable(qualifier)
                }
            }

            /// A comparable copy of assisted arguments.
            ///
            /// A wrapper is created on every update of its parent view, so the snapshot avoids
            /// describing the arguments when it can: `Equatable` arguments are kept and compared with
            /// `==`. Other arguments fall back to comparing their `String(reflecting:)` description.
            struct ArgumentsSnapshot: Equatable {
                private enum Value {
                    case equatable(any Equatable)
                    case description(String)
                }

                private let type: ObjectIdentifier
                private let value: Value

                init<Arguments>(_ arguments: Arguments) {
                    type = ObjectIdentifier(Arguments.self)
                    if let equatable = arguments as? any Equatable {
                        value = .equatable(equatable)
                    } else {
                        value = .description(String(reflecting: arguments))
                    }
                }

                static func == (lhs: Self, rhs: Self) -> Bool {
                    guard lhs.type == rhs.type else {
                        return false
                    }
                    switch (lhs.value, rhs.value) {
                        case let (.equatable(left), .equatable(right)):
                            return isEqual(left, right)
                        case let (.description(left), .description(right)):
                            return left == right
                        case (.equatable, .description),
                             (.description, .equatable):
                            return false
                    }
                }

                private static func isEqual<Left: Equatable>(_ left: Left, _ right: any Equatable) -> Bool {
                    (right as? Left) == left
                }
            }

            let source: Source
            let scope: ObjectIdentifier?
            let qualifier: QualifierSnapshot?
            let arguments: ArgumentsSnapshot?
        #endif
    }
#endif
