import Skein
import XCTest

/// One creation may wait for another several times at once; each wait is tracked on its own.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ConcurrentWaitTests: XCTestCase {
    private final class Service: Sendable {}
    private final class Dependency: Sendable {}

    func testCycleIsReportedAfterOneOfTwoWaitsIsCancelled() async throws {
        try await assertCycleIsReported { resolver in
            let extra = Task { _ = try await resolver.actorGet(Dependency.self) }
            try await Task.sleep(for: .milliseconds(20))
            extra.cancel()
            _ = await extra.result
        }
    }

    func testCycleIsReportedAfterAnUnawaitedAsyncLetEnds() async throws {
        try await assertCycleIsReported { resolver in
            async let _ = resolver.actorGet(Dependency.self)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testConcurrentWaitsInAnAcyclicGraphSucceedAndLeaveNoRecords() async throws {
        let before = WaitGraph.shared.count
        for _ in 0 ..< 50 {
            let application = try await SkeinApplication {
                module {
                    actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            for index in 0 ..< 8 {
                                group.addTask {
                                    let wait = Task { _ = try await resolver.actorGet(Dependency.self) }
                                    if index.isMultiple(of: 2) {
                                        wait.cancel()
                                        _ = await wait.result
                                    } else {
                                        try await wait.value
                                    }
                                }
                            }
                            try await group.waitForAll()
                        }
                        return Service()
                    }
                    actorSingle(Dependency.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                        await Task.yield()
                        return Dependency()
                    }
                }
            }
            try await TimeLimit.run {
                async let service = application.actorGet(Service.self)
                async let dependency = application.actorGet(Dependency.self)
                _ = try await (service, dependency)
                await application.close()
            }
        }
        // Earlier tests may still be winding down, so the count can only have dropped.
        XCTAssertLessThanOrEqual(WaitGraph.shared.count, before)
    }

    func testCancelledCallerDoesNotStartACreation() async throws {
        let runs = LockedCounter()
        let application = try await SkeinApplication {
            module {
                actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    runs.increment()
                    return Service()
                }
                actorFactory(Dependency.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    runs.increment()
                    return Dependency()
                }
            }
        }
        let resolutions: [@Sendable () async throws -> Void] = [
            { _ = try await application.actorGet(Service.self) },
            { _ = try await application.actorGet(Dependency.self) }
        ]
        for resolve in resolutions {
            let started = LifecycleTestGate()
            let caller = Task {
                await started.wait()
                try await resolve()
            }
            caller.cancel()
            await started.open()
            let result = await caller.result
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        }
        XCTAssertEqual(runs.value, 0)

        for resolve in resolutions {
            try await resolve()
        }
        XCTAssertEqual(runs.value, 2)
        await application.close()
    }

    /// Builds a cycle in which the service waits for its dependency twice, and `endOneWait` ends one of the waits.
    private func assertCycleIsReported(
        file: StaticString = #filePath, line: UInt = #line,
        _ endOneWait: @escaping @Sendable (any Resolver) async throws -> Void
    ) async throws {
        let dependencyMayContinue = LifecycleTestGate()
        let application = try await SkeinApplication {
            module {
                actorSingle(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    async let kept = resolver.actorGet(Dependency.self)
                    try await endOneWait(resolver)
                    await dependencyMayContinue.open()
                    _ = try await kept
                    return Service()
                }
                actorSingle(Dependency.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    await dependencyMayContinue.wait()
                    _ = try await resolver.actorGet(Service.self)
                    return Dependency()
                }
            }
        }
        // Started on its own, so that only the recorded waits can reveal the cycle.
        let dependency = Task { try await application.actorGet(Dependency.self) }
        await dependencyMayContinue.waitForArrivals(1)
        do {
            try await TimeLimit.run { _ = try await application.actorGet(Service.self) }
            XCTFail("Expected a cycle", file: file, line: line)
        } catch {
            guard case .circularDependency = (error as? SkeinResolutionError)?.underlying as? SkeinError else {
                return XCTFail("Expected a cycle, got \(error)", file: file, line: line)
            }
        }
        _ = await dependency.result
        try await TimeLimit.run { await application.close() }
    }
}
