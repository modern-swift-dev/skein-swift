import Skein
import XCTest

/// Closing or stopping from inside work that closing itself waits for must return instead of hanging.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ReentrantCloseTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class Earlier: Sendable {}
    private final class Service: Sendable {}
    private final class Part: Sendable {}
    private struct Failure: Error {}

    override func tearDown() async throws {
        await stopSkeinAndClose()
    }

    // MARK: Providers

    func testSingleProviderCanCloseItsApplication() async throws {
        try await assertCloses { probe in
            actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                await probe.application.value?.close()
                probe.returned.increment()
                throw Failure()
            }
        } resolve: { application, _ in _ = try await application.actorGet(Service.self) }
    }

    func testFactoryCalledByASingleCanCloseTheApplication() async throws {
        try await assertCloses { probe in
            actorFactory(Part.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                await probe.application.value?.close()
                probe.returned.increment()
                return Part()
            }
            actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                _ = try await resolver.actorGet(Part.self)
                return Service()
            }
        } resolve: { application, _ in _ = try await application.actorGet(Service.self) }
    }

    func testSingleNeededByAnotherSingleCanCloseTheApplication() async throws {
        try await assertCloses { probe in
            actorSingle(Part.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                await probe.application.value?.close()
                probe.returned.increment()
                return Part()
            }
            actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                _ = try await resolver.actorGet(Part.self)
                return Service()
            }
        } resolve: { application, _ in _ = try await application.actorGet(Service.self) }
    }

    func testScopedProviderCanCloseItsScope() async throws {
        try await assertCloses { probe in
            actorScoped(Session.self, Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                await probe.scope.value?.close()
                probe.returned.increment()
                return Service()
            }
        } resolve: { _, scope in _ = try await scope.actorGet(Service.self) }
    }

    func testScopedProviderCanCloseItsApplication() async throws {
        try await assertCloses { probe in
            actorScoped(Session.self, Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                await probe.application.value?.close()
                probe.returned.increment()
                throw Failure()
            }
        } resolve: { _, scope in _ = try await scope.actorGet(Service.self) }
    }

    /// The disposer waits for the provider, and the provider waits for the disposer's application.
    /// The factory may ask to close the scope before the provider that called it has started waiting.
    func testFactoryCalledByAScopedProviderCanCloseTheScope() async throws {
        try await TimeLimit.run(seconds: 10) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 8 {
                    group.addTask { try await Self.closeScopesFromAFactory(rounds: 1000) }
                }
                try await group.waitForAll()
            }
        }
    }

    private static func closeScopesFromAFactory(rounds: Int) async throws {
        let current = LockedValue<SkeinScopeInstance<Session>>()
        let application = try await SkeinApplication {
            module {
                actorFactory(Part.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    await current.value?.close()
                    return Part()
                }
                actorScoped(Session.self, Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Part.self)
                    return Service()
                }
            }
        }
        for round in 0 ..< rounds {
            let scope = try await application.createScope(Session.self, id: round)
            current.value = scope
            _ = try? await scope.actorGet(Service.self)
            await scope.close()
        }
        current.value = nil
        await application.close()
    }

    func testClosedScopesAreForgotten() async throws {
        let application = try await SkeinApplication { module { nonisolatedScoped(Session.self, Part.self) { _ in Part() } } }
        let before = WaitGraph.shared.count
        try await withThrowingTaskGroup(of: Void.self) { group in
            for task in 0 ..< 4 {
                group.addTask {
                    for round in 0 ..< 2000 {
                        try await application.createScope(Session.self, id: "\(task), \(round)").close()
                    }
                }
            }
            try await group.waitForAll()
        }
        // Every scope the application still tracks has a recorded wait.
        XCTAssertEqual(WaitGraph.shared.count, before)
        await application.close()
    }

    func testProviderCanCloseAnApplicationWhoseDisposerWaitsForIt() async throws {
        let probe = Probe()
        let entered = LifecycleTestGate()
        let other = try await SkeinApplication {
            module {
                actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    await entered.wait()
                    await probe.application.value?.close()
                    return Service()
                }
            }
        }
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Earlier.self, onClose: { _ in
                    _ = try? await other.actorGet(Service.self)
                    probe.disposals.increment()
                }, provider: { _ in Earlier() })
            }
        }
        probe.application.value = application
        _ = try application.nonisolatedGet(Earlier.self)
        try await TimeLimit.run {
            async let service = other.actorGet(Service.self)
            await entered.waitForArrivals(1)
            let closing = Task { await application.close() }
            try await Task.sleep(for: .milliseconds(20))
            await entered.open()
            _ = try await service
            await closing.value
            await other.close()
        }
        XCTAssertEqual(probe.disposals.value, 1)
        probe.application.value = nil
    }

    // MARK: Startup

    @MainActor func testEagerProviderCanStopSkein() async throws {
        // Repeated, because the provider and the startup it cancels race to wait for each other.
        try await TimeLimit.run(seconds: 10) {
            for _ in 0 ..< 2000 {
                await Self.stopSkeinFromAnEagerProvider()
            }
        }
    }

    @MainActor private static func stopSkeinFromAnEagerProvider() async {
        let returned = LockedCounter()
        let disposals = LockedCounter()
        do {
            try await startSkein(validation: .declaredRoots) {
                module {
                    nonisolatedSingle(Earlier.self, onClose: { _ in disposals.increment() }, provider: { _ in Earlier() }).root(.eager)
                    actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                        await stopSkeinAndClose()
                        returned.increment()
                        return Service()
                    }.root(.eager)
                }
            }
            XCTFail("Expected the startup to be cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        await stopSkeinAndClose()
        XCTAssertEqual(disposals.value, 1, "Stopping returned before disposal")
        XCTAssertEqual(returned.value, 1)
        XCTAssertFalse(isSkeinStarted)
    }

    @MainActor func testEagerFactoryCanStopSkein() async throws {
        let startup = Task { @MainActor in
            try await startSkein(validation: .declaredRoots) {
                module {
                    actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                        await stopSkeinAndClose()
                        return Service()
                    }.root(.eager)
                }
            }
        }
        let result = try await TimeLimit.run { await startup.result }
        XCTAssertThrowsError(try result.get())
        XCTAssertFalse(isSkeinStarted)
    }

    @MainActor func testEagerProviderCanEnsureSkeinIsStarted() async throws {
        let installed = LockedValue<Bool>()
        let startup = Task { @MainActor in
            try await startSkeinIfNeeded(validation: .declaredRoots) {
                module {
                    actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                        installed.value = try await startSkeinIfNeeded(validation: .declaredRoots) { module {} }
                        return Service()
                    }.root(.eager)
                }
            }
        }
        let isOwner = try await TimeLimit.run { try await startup.value }
        XCTAssertTrue(isOwner)
        XCTAssertEqual(installed.value, false)
        XCTAssertTrue(isSkeinStarted)
    }

    @MainActor func testDisposerCanStopSkeinWhileAFailedStartupCleansUp() async throws {
        let disposals = LockedCounter()
        let startup = Task { @MainActor in
            try await startSkein(validation: .declaredRoots) {
                module {
                    nonisolatedSingle(Earlier.self, onClose: { _ in
                        await stopSkeinAndClose()
                        disposals.increment()
                    }, provider: { _ in Earlier() }).root(.eager)
                    nonisolatedSingle(Service.self) { _ in throw Failure() }.root(.eager)
                }
            }
        }
        let result = try await TimeLimit.run { await startup.result }
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(disposals.value, 1)
        XCTAssertFalse(isSkeinStarted)
    }

    // MARK: Helpers

    private final class Probe: Sendable {
        let application = LockedValue<SkeinApplication>()
        let scope = LockedValue<SkeinScopeInstance<Session>>()
        let returned = LockedCounter()
        let disposals = LockedCounter()
    }

    /// Resolves a service whose provider closes its owner, then closes the application from outside.
    private func assertCloses(
        file: StaticString = #filePath, line: UInt = #line,
        @ModuleBuilder _ bindings: @escaping @MainActor @Sendable (Probe) -> [Skein.Binding],
        resolve: @escaping @Sendable (SkeinApplication, SkeinScopeInstance<Session>) async throws -> Void
    ) async throws {
        let probe = Probe()
        let application = try await SkeinApplication {
            module {
                bindings(probe)
                nonisolatedScoped(Session.self, Earlier.self, onClose: { _ in probe.disposals.increment() }, provider: { _ in Earlier() })
            }
        }
        let scope = try await application.createScope(Session.self, id: 1)
        probe.application.value = application
        probe.scope.value = scope
        _ = try scope.nonisolatedGet(Earlier.self)
        do {
            try await TimeLimit.run { try await resolve(application, scope) }
            XCTFail("Expected the resolution to fail because its owner closed", file: file, line: line)
        } catch let error as TimeLimit.Exceeded {
            throw error
        } catch {}
        try await TimeLimit.run {
            await scope.close()
            await application.close()
        }
        XCTAssertEqual(probe.returned.value, 1, file: file, line: line)
        XCTAssertEqual(probe.disposals.value, 1, file: file, line: line)
        XCTAssertThrowsError(try application.nonisolatedGet(Earlier.self), file: file, line: line)
        probe.application.value = nil
        probe.scope.value = nil
    }
}
