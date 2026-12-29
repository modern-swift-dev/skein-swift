import Skein
import XCTest

/// Closing releases MainActor services on the main actor, so that their `deinit` can rely on it.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class MainActorReleaseTests: XCTestCase {
    private enum Session: SkeinScope {}

    /// Records where each service was released.
    private final class Releases: Sendable {
        let names = LockedValue<[String]>()

        func append(_ name: String) {
            names.value = (names.value ?? []) + ["\(name) \(Thread.isMainThread ? "main" : "elsewhere")"]
        }
    }

    @MainActor private final class First {
        let releases: Releases
        init(_ releases: Releases) { self.releases = releases }
        deinit { releases.append("first") }
    }

    @MainActor private final class Second {
        let releases: Releases
        init(_ releases: Releases) { self.releases = releases }
        deinit { releases.append("second") }
    }

    private final class Concurrent: Sendable {
        let releases: Releases
        init(_ releases: Releases) { self.releases = releases }
        deinit { releases.append("concurrent") }
    }

    func testSingles() async throws {
        let releases = Releases()
        let application = try await SkeinApplication {
            module {
                single(First.self, provider: { _ in First(releases) })
                single(Second.self, onClose: { _ in releases.append("disposing second") }, provider: { _ in Second(releases) })
            }
        }
        try await MainActor.run {
            _ = try application.get(First.self)
            _ = try application.get(Second.self)
        }
        await application.close()
        XCTAssertEqual(releases.names.value, ["disposing second main", "second main", "first main"])
    }

    func testScopedServices() async throws {
        let releases = Releases()
        let application = try await SkeinApplication {
            module {
                scoped(Session.self, First.self, onClose: { _ in releases.append("disposing first") }, provider: { _ in First(releases) })
                scoped(Session.self, Second.self, provider: { _ in Second(releases) })
            }
        }
        let scope = try await application.createScope(Session.self, id: 1)
        try await MainActor.run {
            _ = try scope.get(First.self)
            _ = try scope.get(Second.self)
        }
        await scope.close()
        XCTAssertEqual(releases.names.value, ["second main", "disposing first main", "first main"])
        await application.close()
    }

    func testSeededService() async throws {
        let releases = Releases()
        let application = try await SkeinApplication {
            module { scoped(Session.self, First.self, provider: { _ in First(releases) }) }
        }
        let scope = try await MainActor.run {
            try application.createScope(Session.self, id: 1, seeding: First(releases), as: First.self)
        }
        await scope.close()
        XCTAssertEqual(releases.names.value, ["first main"])
        await application.close()
    }

    func testOtherServicesAreNotMovedToTheMainActor() async throws {
        let releases = Releases()
        let application = try await SkeinApplication {
            module { nonisolatedSingle(Concurrent.self, provider: { _ in Concurrent(releases) }) }
        }
        _ = try application.nonisolatedGet(Concurrent.self)
        await application.close()
        XCTAssertEqual(releases.names.value, ["concurrent elsewhere"])
    }
}
