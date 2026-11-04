import Skein
import XCTest

@MainActor final class ResolutionTraceTests: XCTestCase {
    private final class Entry: Sendable {}
    private final class Middle: Sendable {}
    private final class Inner: Sendable {}

    func testCycleThatStartsMidPathReportsOnlyTheRepeatingFrames() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedFactory(Entry.self) { resolver in
                    _ = try resolver.nonisolatedGet(Middle.self)
                    return Entry()
                }
                nonisolatedFactory(Middle.self) { resolver in
                    _ = try resolver.nonisolatedGet(Inner.self)
                    return Middle()
                }
                nonisolatedFactory(Inner.self) { resolver in
                    _ = try resolver.nonisolatedGet(Middle.self)
                    return Inner()
                }
            }
        }

        XCTAssertThrowsError(try application.nonisolatedGet(Entry.self)) { error in
            guard let resolution = error as? SkeinResolutionError,
                  case let .circularDependency(path) = resolution.underlying as? SkeinError else {
                return XCTFail("Expected a circular dependency, got \(error)")
            }
            XCTAssertEqual(path, [
                String(reflecting: Middle.self),
                String(reflecting: Inner.self),
                String(reflecting: Middle.self)
            ])
            XCTAssertEqual(resolution.path.map(\.type), [
                String(reflecting: Entry.self),
                String(reflecting: Middle.self),
                String(reflecting: Inner.self),
                String(reflecting: Middle.self)
            ])
        }
    }
}
