import Skein
import XCTest

/// Empty and seeded scopes are created under the same rules.
final class ScopeCreationTests: XCTestCase {
    private class BaseFlow: SkeinScope {}
    private final class DerivedFlow: BaseFlow {}
    private struct Service: Sendable { let source: String }

    func testEmptyScopeCanBeCreatedWithoutActorIsolation() async throws {
        let application = try await SkeinApplication {
            module { nonisolatedScoped(BaseFlow.self, Service.self) { _ in Service(source: "base") } }
        }
        func createSynchronously() throws -> String {
            try application.createScope(BaseFlow.self, id: 1).nonisolatedGet(Service.self).source
        }
        XCTAssertEqual(try createSynchronously(), "base")
        await application.close()
    }

    /// The static type of the kind counts, because it is the only one resolution can know.
    func testKindPassedAsASuperclassMetatype() async throws {
        let kind: BaseFlow.Type = DerivedFlow.self
        let application = try await SkeinApplication {
            module {
                nonisolatedScoped(kind, Service.self) { _ in Service(source: "base") }
                nonisolatedScoped(DerivedFlow.self, Service.self) { _ in Service(source: "derived") }
            }
        }
        let empty = try application.createScope(kind, id: 1)
        XCTAssertEqual(try empty.nonisolatedGet(Service.self).source, "base")
        let seeded = try application.createScope(kind, id: 2, seeding: Service(source: "seed"), as: Service.self)
        XCTAssertEqual(try seeded.nonisolatedGet(Service.self).source, "seed")
        XCTAssertThrowsError(try application.createScope(BaseFlow.self, id: 1)) {
            XCTAssertEqual($0 as? SkeinError, .duplicateScope(scope: String(reflecting: BaseFlow.self), id: "1"))
        }
        XCTAssertNoThrow(try application.createScope(DerivedFlow.self, id: 1))
        await application.close()
    }

    func testSeedOnlyMatchesABindingOfTheStaticKind() async throws {
        let kind: BaseFlow.Type = DerivedFlow.self
        let application = try await SkeinApplication {
            module { nonisolatedScoped(DerivedFlow.self, Service.self) { _ in Service(source: "derived") } }
        }
        // Accepting it would create a scope in which the seed can never be found.
        XCTAssertThrowsError(try application.createScope(kind, id: 1, seeding: Service(source: "seed"), as: Service.self)) {
            XCTAssertEqual($0 as? SkeinError, .missingBinding(type: String(reflecting: Service.self), qualifier: nil))
        }
        await application.close()
    }

    func testIDsCompareAsAnyHashable() async throws {
        let application = try await SkeinApplication {}
        _ = try application.createScope(BaseFlow.self, id: 1)
        XCTAssertThrowsError(try application.createScope(BaseFlow.self, id: Int64(1))) {
            XCTAssertEqual($0 as? SkeinError, .duplicateScope(scope: String(reflecting: BaseFlow.self), id: "1"))
        }
        await application.close()
    }
}
