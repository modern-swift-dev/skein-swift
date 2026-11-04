#if canImport(SwiftUI) && DEBUG
    import Skein
    @testable import SkeinSwiftUI
    import XCTest

    /// Pins how DEBUG diagnostics compare a wrapper's inputs across updates.
    final class ResolutionConfigurationTests: XCTestCase {
        private final class DescriptionCounter {
            var value = 0
        }

        private struct EquatableArguments: Equatable, CustomDebugStringConvertible {
            let id: Int
            let counter: DescriptionCounter

            var debugDescription: String {
                counter.value += 1
                return "equatable arguments"
            }

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.id == rhs.id
            }
        }

        private struct OpaqueArguments: CustomDebugStringConvertible {
            let label: String

            var debugDescription: String {
                label
            }
        }

        private enum Region: SkeinQualifier {
            case east
            case west
        }

        private final class Model {}

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        @MainActor func testEquatableArgumentsAreComparedWithoutBeingDescribed() {
            let counter = DescriptionCounter()

            let first = ResolutionRequest<Model>.assisted(arguments: EquatableArguments(id: 1, counter: counter), qualifier: nil)
            let same = ResolutionRequest<Model>.assisted(arguments: EquatableArguments(id: 1, counter: counter), qualifier: nil)
            let changed = ResolutionRequest<Model>.assisted(arguments: EquatableArguments(id: 2, counter: counter), qualifier: nil)

            XCTAssertEqual(first.configuration, same.configuration)
            XCTAssertNotEqual(first.configuration, changed.configuration)
            XCTAssertEqual(counter.value, 0)
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        @MainActor func testOtherArgumentsAreComparedByDescription() {
            let first = ResolutionRequest<Model>.assisted(arguments: OpaqueArguments(label: "a"), qualifier: nil)
            let same = ResolutionRequest<Model>.assisted(arguments: OpaqueArguments(label: "a"), qualifier: nil)
            let changed = ResolutionRequest<Model>.assisted(arguments: OpaqueArguments(label: "b"), qualifier: nil)

            XCTAssertEqual(first.configuration, same.configuration)
            XCTAssertNotEqual(first.configuration, changed.configuration)
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        @MainActor func testArgumentsOfDifferentTypesAreNotEqual() {
            let integer = ResolutionRequest<Model>.assisted(arguments: 1, qualifier: nil)
            let text = ResolutionRequest<Model>.assisted(arguments: "1", qualifier: nil)

            XCTAssertNotEqual(integer.configuration, text.configuration)
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        @MainActor func testQualifiersAreComparedByValue() {
            let east = ResolutionRequest<Model>.plain(qualifier: Region.east)

            XCTAssertEqual(east.configuration, ResolutionRequest<Model>.plain(qualifier: Region.east).configuration)
            XCTAssertNotEqual(east.configuration, ResolutionRequest<Model>.plain(qualifier: Region.west).configuration)
            XCTAssertNotEqual(east.configuration, ResolutionRequest<Model>.plain(qualifier: nil).configuration)
        }
    }
#endif
