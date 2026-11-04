import Foundation
import Skein
import XCTest

@MainActor final class CachedSingleResolutionTests: XCTestCase {
    private final class Shared: Sendable {}

    private struct Region: SkeinQualifier {
        let name: String
    }

    private final class LockedIdentities: @unchecked Sendable {
        private let lock = NSLock()
        private var identities: Set<ObjectIdentifier> = []

        var count: Int {
            lock.withLock { identities.count }
        }

        func insert(_ object: AnyObject) {
            lock.withLock { _ = identities.insert(ObjectIdentifier(object)) }
        }
    }

    func testConcurrentFirstResolutionReturnsTheSameCachedInstanceToEveryCaller() async throws {
        let constructions = LockedCounter()
        let failures = LockedCounter()
        let identities = LockedIdentities()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Shared.self) { _ in
                    constructions.increment()
                    return Shared()
                }
            }
        }

        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            do {
                try identities.insert(application.nonisolatedGet(Shared.self))
            } catch {
                failures.increment()
            }
        }

        XCTAssertEqual(failures.value, 0)
        XCTAssertEqual(constructions.value, 1)
        XCTAssertEqual(identities.count, 1)
    }

    func testQualifiedSinglesAreCachedPerQualifier() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Shared.self, qualifier: Region(name: "east")) { _ in Shared() }
                nonisolatedSingle(Shared.self, qualifier: Region(name: "west")) { _ in Shared() }
            }
        }

        let east = try application.nonisolatedGet(Shared.self, qualifier: Region(name: "east"))
        let west = try application.nonisolatedGet(Shared.self, qualifier: Region(name: "west"))

        XCTAssertFalse(east === west)
        XCTAssertTrue(try east === application.nonisolatedGet(Shared.self, qualifier: Region(name: "east")))
        XCTAssertTrue(try west === application.get(Shared.self, qualifier: Region(name: "west")))
    }
}
