import Skein
import XCTest

/// Owners that close each other finish closing, in the documented order.
final class OverlappingCloseTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class First: Sendable {}
    private final class Last: Sendable {}
    private final class Root: Sendable {}

    /// The applications and scopes that disposers close, and what was disposed.
    private final class Probe: Sendable {
        let application = LockedValue<SkeinApplication>()
        let other = LockedValue<SkeinApplication>()
        let scopes = LockedValue<[SkeinScopeInstance<Session>]>()
        let recorder = LifecycleTestRecorder()
        let entered = LifecycleTestGate()

        func reset() {
            application.value = nil
            other.value = nil
            scopes.value = nil
        }
    }

    func testScopeDisposerCanCloseAnApplicationThatIsAlreadyClosing() async throws {
        let probe = Probe()
        let application = try await Self.makeApplication(probe) {
            await probe.entered.wait()
            await probe.application.value?.close()
        }
        let scope = try await application.createScope(Session.self, id: 1)
        probe.application.value = application
        try Self.resolveAll(application, scope)
        try await TimeLimit.run {
            async let closingScope: Void = scope.close()
            await probe.entered.waitForArrivals(1)
            async let closingApplication: Void = {
                await application.close()
                await probe.recorder.append("application closed")
            }()
            try await Task.sleep(for: .milliseconds(20))
            await probe.entered.open()
            _ = await (closingScope, closingApplication)
        }
        let values = await probe.recorder.values
        XCTAssertEqual(values, ["last", "first", "root", "application closed"])
        probe.reset()
    }

    func testScopeIsFullyDisposedBeforeTheApplicationItsDisposerCloses() async throws {
        let probe = Probe()
        let application = try await Self.makeApplication(probe) { await probe.application.value?.close() }
        let scope = try await application.createScope(Session.self, id: 1)
        probe.application.value = application
        try Self.resolveAll(application, scope)
        try await TimeLimit.run {
            await scope.close()
            await probe.recorder.append("scope closed")
            await application.close()
        }
        let values = await probe.recorder.values.filter { $0 != "scope closed" }
        XCTAssertEqual(values, ["last", "first", "root"])
        probe.reset()
    }

    func testTwoScopesWhoseDisposersCloseEachOtherFinishClosing() async throws {
        let probe = Probe()
        let application = try await Self.makeApplication(probe) {
            await probe.entered.wait()
            for scope in probe.scopes.value ?? [] {
                await scope.close()
            }
        }
        let scopes = try await [
            application.createScope(Session.self, id: 1),
            application.createScope(Session.self, id: 2)
        ]
        probe.scopes.value = scopes
        try scopes.forEach { try Self.resolveAll(application, $0) }
        try await TimeLimit.run {
            async let first: Void = scopes[0].close()
            async let second: Void = scopes[1].close()
            await probe.entered.waitForArrivals(2)
            await probe.entered.open()
            _ = await (first, second)
            await application.close()
        }
        let values = await probe.recorder.values
        XCTAssertEqual(values.sorted(), ["first", "first", "last", "last", "root"])
        XCTAssertEqual(values.last, "root")
        probe.reset()
    }

    func testTwoApplicationsWhoseDisposersCloseEachOtherFinishClosing() async throws {
        let probe = Probe()
        let makeApplication: @Sendable () async throws -> SkeinApplication = {
            try await SkeinApplication {
                module {
                    nonisolatedSingle(Root.self, onClose: { _ in
                        await probe.entered.wait()
                        await probe.application.value?.close()
                        await probe.other.value?.close()
                        await probe.recorder.append("root")
                    }, provider: { _ in Root() })
                }
            }
        }
        let application = try await makeApplication()
        let other = try await makeApplication()
        probe.application.value = application
        probe.other.value = other
        _ = try (application.nonisolatedGet(Root.self), other.nonisolatedGet(Root.self))
        try await TimeLimit.run {
            async let first: Void = application.close()
            async let second: Void = other.close()
            await probe.entered.waitForArrivals(2)
            await probe.entered.open()
            _ = await (first, second)
        }
        let values = await probe.recorder.values
        XCTAssertEqual(values, ["root", "root"])
        probe.reset()
    }

    private static func makeApplication(
        _ probe: Probe,
        whenLastCloses: @escaping @Sendable () async -> Void
    ) async throws -> SkeinApplication {
        try await SkeinApplication {
            module {
                nonisolatedSingle(Root.self, onClose: { _ in await probe.recorder.append("root") }, provider: { _ in Root() })
                nonisolatedScoped(Session.self, First.self, onClose: { _ in
                    await probe.recorder.append("first")
                }, provider: { _ in First() })
                nonisolatedScoped(Session.self, Last.self, onClose: { _ in
                    await whenLastCloses()
                    await probe.recorder.append("last")
                }, provider: { _ in Last() })
            }
        }
    }

    private static func resolveAll(_ application: SkeinApplication, _ scope: SkeinScopeInstance<Session>) throws {
        _ = try application.nonisolatedGet(Root.self)
        _ = try scope.nonisolatedGet(First.self)
        _ = try scope.nonisolatedGet(Last.self)
    }
}
