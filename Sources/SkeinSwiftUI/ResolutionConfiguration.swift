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
            /// `==`, and other class instances, optional or not, with `===`. Anything else falls back to
            /// comparing its `String(reflecting:)` description, which does not show that a class instance
            /// inside a struct, tuple or collection was replaced by another one.
            struct ArgumentsSnapshot: Equatable {
                private enum Value {
                    case equatable(any Equatable)
                    case object(AnyObject)
                    case description(String)
                }

                private let type: ObjectIdentifier
                private let value: Value

                init<Arguments>(_ arguments: Arguments) {
                    type = ObjectIdentifier(Arguments.self)
                    if let equatable = arguments as? any Equatable {
                        value = .equatable(equatable)
                    } else if let object = Self.object(in: arguments) {
                        value = .object(object)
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
                        case let (.object(left), .object(right)):
                            return left === right
                        case let (.description(left), .description(right)):
                            return left == right
                        case (.equatable, _),
                             (.object, _),
                             (.description, _):
                            return false
                    }
                }

                private static func object(in arguments: Any) -> AnyObject? {
                    if Swift.type(of: arguments) is AnyClass {
                        return arguments as AnyObject
                    }
                    let mirror = Mirror(reflecting: arguments)
                    guard mirror.displayStyle == .optional, let wrapped = mirror.children.first else {
                        return nil
                    }
                    return object(in: wrapped.value)
                }

                private static func isEqual<Left: Equatable>(_ left: Left, _ right: any Equatable) -> Bool {
                    (right as? Left) == left
                }
            }

            let source: Source
            let scope: ObjectIdentifier?
            let qualifier: QualifierSnapshot?
            let arguments: ArgumentsSnapshot?

            /// Whether the wrapper resolves from the application in its own environment.
            ///
            /// A wrapper with `in:` uses the application of its scope, and an explicit model uses none.
            var usesApplication: Bool {
                source == .resolution && scope == nil
            }

            /// Names the inputs that differ from another configuration, as shown in a warning.
            ///
            /// - Parameter other: The configuration to compare with.
            /// - Returns: The names of the changed inputs, or an empty array when nothing changed.
            func changes(to other: Self) -> [String] {
                guard source == other.source else {
                    return ["instance"]
                }
                return [
                    ("scope kind", scope == other.scope),
                    ("qualifier", qualifier == other.qualifier),
                    ("arguments", arguments == other.arguments)
                ].compactMap { name, isEqual in isEqual ? nil : name }
            }
        #endif
    }
#endif
