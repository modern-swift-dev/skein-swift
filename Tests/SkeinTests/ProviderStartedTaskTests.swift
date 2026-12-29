import Skein
import XCTest

/// A task started by a provider inherits its resolution path, which must not outlive the provider.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ProviderStartedTaskTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class Service: Sendable {}
    private final class Dependent: Sendable {}
    private struct Failure: Error {}
    private typealias Work = @Sendable (any Resolver) async throws -> Void

    /// Starts one task from the first provider run and lets the test open it.
    private final class Starter: Sendable {
        let gate = LifecycleTestGate()
        let task = LockedValue<Task<Void, Error>>()
        let runs = LockedCounter()

        func start(_ resolver: any Resolver, _ work: @escaping Work) {
            runs.increment()
            guard task.value == nil else {
                return
            }
            task.value = Task { [gate] in
                await gate.wait()
                try await work(resolver)
            }
        }

        func finish() async throws {
            await gate.open()
            let task = task.value
            try await TimeLimit.run { try await task?.value }
        }
    }

    // MARK: After the provider has returned

    func testTaskResolvesTheServiceOfTheFinishedProviderThatStartedIt() async throws {
        let get: Work = { _ = try await $0.actorGet(Service.self) }
        for (name, makeBinding) in Self.bindings(get) {
            let starter = Starter()
            let application = try await SkeinApplication { module { makeBinding(starter) } }
            let scope = try await application.createScope(Session.self, id: 1)
            try await get(scope)
            do {
                try await starter.finish()
            } catch {
                XCTFail("\(name): \(error)")
            }
            await application.close()
        }
    }

    func testTaskStartedByAFailedProviderCanRetryTheResolution() async throws {
        let starter = Starter()
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Service.self) { resolver in
                    starter.start(resolver) { _ = try $0.nonisolatedGet(Service.self) }
                    if starter.runs.value == 1 {
                        throw Failure()
                    }
                    return Service()
                }
            }
        }
        XCTAssertThrowsError(try application.nonisolatedGet(Service.self))
        try await starter.finish()
        XCTAssertEqual(starter.runs.value, 2)
        await application.close()
    }

    func testTaskStartedByAFailedCustomActorProviderCanRetryTheResolution() async throws {
        let starter = Starter()
        let application = try await SkeinApplication {
            module {
                actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    starter.start(resolver) { _ = try await $0.actorGet(Service.self) }
                    if starter.runs.value == 1 {
                        throw Failure()
                    }
                    return Service()
                }
            }
        }
        do {
            _ = try await application.actorGet(Service.self)
            XCTFail("Expected a failure")
        } catch {}
        try await starter.finish()
        XCTAssertEqual(starter.runs.value, 2)
        await application.close()
    }

    func testErrorsInATaskOmitProvidersThatHaveFinished() async throws {
        let starter = Starter()
        let application = try await SkeinApplication {
            module {
                factory(Service.self) { resolver in
                    starter.start(resolver) { _ = try await $0.get(Dependent.self) }
                    return Service()
                }
            }
        }
        _ = try await application.get(Service.self)
        do {
            try await starter.finish()
            XCTFail("Expected missingBinding")
        } catch let error as SkeinResolutionError {
            XCTAssertEqual(error.path.map(\.type), [String(reflecting: Dependent.self)])
        }
        await application.close()
    }

    // MARK: While the provider is still running

    func testTaskMayResolveADependentWhileASynchronousProviderIsStillRunning() async throws {
        let finished = LockedValue<Bool>()
        let started = LockedValue<Task<Void, Error>>()
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Service.self) { resolver in
                    let entered = DispatchSemaphore(value: 0)
                    started.value = Task {
                        entered.signal()
                        _ = try resolver.nonisolatedGet(Dependent.self)
                        finished.value = true
                    }
                    entered.wait()
                    // Lets the task reach this service, which is still being created.
                    usleep(50000)
                    return Service()
                }
                nonisolatedSingle(Dependent.self) { resolver in
                    _ = try resolver.nonisolatedGet(Service.self)
                    return Dependent()
                }
            }
        }
        try await TimeLimit.run {
            _ = try application.nonisolatedGet(Service.self)
            try await started.value?.value
        }
        XCTAssertEqual(finished.value, true)
        await application.close()
    }

    // MARK: Cycles

    func testCyclesThroughWorkTheProviderAwaitsAreReported() async throws {
        let dependent: Work = { _ = try await $0.actorGet(Dependent.self) }
        let forms: [(String, Work)] = [
            ("direct", dependent),
            ("async let", { resolver in
                async let work: Void = dependent(resolver)
                try await work
            }),
            ("task group", { resolver in
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await dependent(resolver) }
                    try await group.waitForAll()
                }
            }),
            ("awaited task", { resolver in try await Task { try await dependent(resolver) }.value })
        ]
        for (name, form) in forms {
            for lifetime in ["single", "factory"] {
                let application = try await SkeinApplication {
                    module {
                        if lifetime == "single" {
                            actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                                try await form(resolver)
                                return Service()
                            }
                        } else {
                            actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                                try await form(resolver)
                                return Service()
                            }
                        }
                        actorSingle(Dependent.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                            _ = try await resolver.actorGet(Service.self)
                            return Dependent()
                        }
                    }
                }
                do {
                    try await TimeLimit.run { _ = try await application.actorGet(Service.self) }
                    XCTFail("\(name), \(lifetime): expected a cycle")
                } catch {
                    guard case .circularDependency = (error as? SkeinResolutionError)?.underlying as? SkeinError else {
                        XCTFail("\(name), \(lifetime): \(error)")
                        continue
                    }
                }
            }
        }
    }

    func testCycleThroughATaskOfAFinishedFactoryIsReported() async throws {
        let part: Work = { _ = try await $0.actorGet(Service.self) }
        let factories: [(String, @MainActor @Sendable (Starter) -> Skein.Binding)] = [
            ("synchronous", { starter in nonisolatedFactory(Dependent.self) { starter.start($0, part); return Dependent() } }),
            ("custom actor", { starter in
                actorFactory(Dependent.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor in
                    starter.start($0, part)
                    return Dependent()
                }
            })
        ]
        for (name, makeFactory) in factories {
            let starter = Starter()
            let application = try await SkeinApplication {
                module {
                    makeFactory(starter)
                    actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                        _ = try await resolver.actorGet(Dependent.self)
                        // The factory has returned, but this provider still encloses the task it started.
                        try await starter.finish()
                        return Service()
                    }
                }
            }
            do {
                _ = try await application.actorGet(Service.self)
                XCTFail("\(name): expected a cycle")
            } catch {
                guard case .circularDependency = (error as? SkeinResolutionError)?.underlying as? SkeinError else {
                    XCTFail("\(name): \(error)")
                    continue
                }
            }
        }
    }

    /// One binding of each lifetime and isolation, whose provider starts a task that runs `work`.
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private static func bindings(
        _ work: @escaping Work
    ) -> [(String, @MainActor @Sendable (Starter) -> Skein.Binding)] {
        [
            ("single", { starter in single(Service.self) { starter.start($0, work); return Service() } }),
            ("factory", { starter in factory(Service.self) { starter.start($0, work); return Service() } }),
            ("scoped", { starter in scoped(Session.self, Service.self) { starter.start($0, work); return Service() } }),
            ("nonisolatedFactory", { starter in nonisolatedFactory(Service.self) { starter.start($0, work); return Service() } }),
            ("nonisolatedScoped", { starter in nonisolatedScoped(Session.self, Service.self) { starter.start($0, work); return Service() } }),
            ("actorSingle", { starter in
                actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor in starter.start($0, work); return Service() }
            }),
            ("actorFactory", { starter in
                actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor in starter.start($0, work); return Service() }
            }),
            ("actorScoped", { starter in
                actorScoped(Session.self, Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor in starter.start($0, work); return Service() }
            })
        ]
    }
}
