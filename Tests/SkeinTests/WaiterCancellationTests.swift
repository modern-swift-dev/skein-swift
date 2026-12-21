import Skein
import XCTest

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class WaiterCancellationTests: XCTestCase {
    private final class SharedValue: Sendable {}
    private final class WaitingValue: Sendable {}
    private final class AwaitedValue: Sendable {}
    private enum SharedScope: SkeinScope {}

    @MainActor func testCancelledApplicationWaiterThrowsCancellationErrorBeforeSharedCreationFinishes() async throws {
        let gate = LifecycleTestGate()
        let creations = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorSingle(SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    creations.increment()
                    await gate.wait()
                    return SharedValue()
                }
            }
        }

        let first = Task { try await application.actorGet(SharedValue.self) }
        await gate.waitForArrivals(1)
        let cancelledReturned = expectation(description: "cancelled waiter returned")
        let cancelled = Task {
            defer { cancelledReturned.fulfill() }
            return try await application.actorGet(SharedValue.self)
        }
        cancelled.cancel()
        await fulfillment(of: [cancelledReturned], timeout: 2)
        let second = Task { try await application.actorGet(SharedValue.self) }
        await gate.open()

        await assertBareCancellation(cancelled)
        let firstValue = try await first.value
        let secondValue = try await second.value
        XCTAssertTrue(firstValue === secondValue)
        XCTAssertEqual(creations.value, 1)
    }

    @MainActor func testCancelledScopeWaiterThrowsCancellationErrorBeforeSharedCreationFinishes() async throws {
        let gate = LifecycleTestGate()
        let creations = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorScoped(SharedScope.self, SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    creations.increment()
                    await gate.wait()
                    return SharedValue()
                }
            }
        }
        let scope = try application.createScope(SharedScope.self, id: 1)

        let first = Task { try await scope.actorGet(SharedValue.self) }
        await gate.waitForArrivals(1)
        let cancelledReturned = expectation(description: "cancelled scope waiter returned")
        let cancelled = Task {
            defer { cancelledReturned.fulfill() }
            return try await scope.actorGet(SharedValue.self)
        }
        cancelled.cancel()
        await fulfillment(of: [cancelledReturned], timeout: 2)
        let second = Task { try await scope.actorGet(SharedValue.self) }
        await gate.open()

        await assertBareCancellation(cancelled)
        let firstValue = try await first.value
        let secondValue = try await second.value
        XCTAssertTrue(firstValue === secondValue)
        XCTAssertEqual(creations.value, 1)
        await scope.close()
    }

    @MainActor func testFailedApplicationCreationWithoutWaitersIsRetriedByTheNextResolution() async throws {
        let gate = LifecycleTestGate()
        let attempts = LockedCounter()
        let failures = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorSingle(SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    attempts.increment()
                    guard attempts.value > 1 else {
                        await gate.wait()
                        failures.increment()
                        throw ProviderFailure.failed
                    }
                    return SharedValue()
                }
            }
        }

        try await failCreationWithoutWaiters(gate: gate, failures: failures) {
            _ = try await application.actorGet(SharedValue.self)
        }

        _ = try await application.actorGet(SharedValue.self)
        XCTAssertEqual(attempts.value, 2)
        await application.close()
    }

    @MainActor func testFailedScopeCreationWithoutWaitersIsRetriedByTheNextResolution() async throws {
        let gate = LifecycleTestGate()
        let attempts = LockedCounter()
        let failures = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorScoped(SharedScope.self, SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    attempts.increment()
                    guard attempts.value > 1 else {
                        await gate.wait()
                        failures.increment()
                        throw ProviderFailure.failed
                    }
                    return SharedValue()
                }
            }
        }
        let scope = try application.createScope(SharedScope.self, id: 1)

        try await failCreationWithoutWaiters(gate: gate, failures: failures) {
            _ = try await scope.actorGet(SharedValue.self)
        }

        _ = try await scope.actorGet(SharedValue.self)
        XCTAssertEqual(attempts.value, 2)
        await application.close()
    }

    @MainActor func testClosingTheApplicationCancelsACreationInProgress() async throws {
        let started = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorSingle(SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    started.increment()
                    try await Task.sleep(for: .seconds(30))
                    return SharedValue()
                }
            }
        }
        let waiter = Task { try await application.actorGet(SharedValue.self) }
        while started.value == 0 {
            await Task.yield()
        }

        let closed = expectation(description: "application closed")
        Task {
            await application.close()
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 5)

        await assertUnderlyingError(of: waiter, is: .applicationClosed)
    }

    @MainActor func testClosingAScopeCancelsACreationInProgress() async throws {
        let started = LockedCounter()
        let application = try SkeinApplication {
            module {
                actorScoped(SharedScope.self, SharedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    started.increment()
                    try await Task.sleep(for: .seconds(30))
                    return SharedValue()
                }
            }
        }
        let scope = try application.createScope(SharedScope.self, id: 1)
        let waiter = Task { try await scope.actorGet(SharedValue.self) }
        while started.value == 0 {
            await Task.yield()
        }

        let closed = expectation(description: "scope closed")
        Task {
            await scope.close()
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 5)

        await assertUnderlyingError(of: waiter, is: .scopeClosed(scope: String(reflecting: SharedScope.self), id: "1"))
        await application.close()
    }

    /// A cancelled waiter inside a creation must remove its wait edge. Otherwise the
    /// awaited creation resolving the waiting one would be reported as a false cycle.
    @MainActor func testCancelledWaiterRemovesItsAsyncWaitEdge() async throws {
        let awaitedGate = LifecycleTestGate()
        let waitingGate = LifecycleTestGate()
        let waiterReturned = expectation(description: "nested waiter returned")
        let application = try SkeinApplication {
            module {
                actorSingle(AwaitedValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    await awaitedGate.wait()
                    _ = try await resolver.actorGet(WaitingValue.self)
                    return AwaitedValue()
                }
                actorSingle(WaitingValue.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    let waiter = Task { try await resolver.actorGet(AwaitedValue.self) }
                    waiter.cancel()
                    _ = await waiter.result
                    waiterReturned.fulfill()
                    await waitingGate.wait()
                    return WaitingValue()
                }
            }
        }

        let awaited = Task { try await application.actorGet(AwaitedValue.self) }
        await awaitedGate.waitForArrivals(1)
        let waiting = Task { try await application.actorGet(WaitingValue.self) }
        await fulfillment(of: [waiterReturned], timeout: 2)
        await awaitedGate.open()
        await waitingGate.open()

        _ = try await waiting.value
        _ = try await awaited.value
    }

    /// Starts a creation through `resolve`, cancels its only waiter, then lets the creation fail.
    @MainActor private func failCreationWithoutWaiters(
        gate: LifecycleTestGate,
        failures: LockedCounter,
        _ resolve: @escaping @MainActor @Sendable () async throws -> Void
    ) async throws {
        let waiter = Task { try await resolve() }
        await gate.waitForArrivals(1)
        waiter.cancel()
        await assertBareCancellation(waiter)
        await gate.open()
        while failures.value == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        // Lets the creation task finish handling the failure it just threw.
        try await Task.sleep(for: .milliseconds(100))
    }

    @MainActor private func assertUnderlyingError(
        of task: Task<some Any, Error>,
        is expected: SkeinError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await task.value
            XCTFail("Expected the waiter to throw", file: file, line: line)
        } catch {
            let underlying = (error as? SkeinResolutionError)?.underlying as? SkeinError
            XCTAssertEqual(underlying, expected, "Unexpected error \(error)", file: file, line: line)
        }
    }

    @MainActor private func assertBareCancellation(
        _ task: Task<some Any, Error>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await task.value
            XCTFail("Expected the cancelled waiter to throw", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)", file: file, line: line)
        }
    }
}
