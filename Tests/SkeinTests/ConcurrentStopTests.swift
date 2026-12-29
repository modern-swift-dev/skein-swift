import Skein
import XCTest

/// `stopSkeinAndClose()` returns once disposal has finished, whichever caller started it.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ConcurrentStopTests: XCTestCase {
    private final class Service: Sendable {}

    @MainActor override func setUp() async throws {
        stopSkein()
    }

    @MainActor override func tearDown() async throws {
        await stopSkeinAndClose()
    }

    @MainActor func testEveryCallerWaitsForDisposal() async throws {
        let gate = LifecycleTestGate()
        let recorder = LifecycleTestRecorder()
        try startSlowlyClosing(gate, recorder)
        let callers = (1 ... 3).map { _ in
            Task {
                await stopSkeinAndClose()
                await recorder.append("returned")
            }
        }
        await gate.waitForArrivals(1)
        XCTAssertFalse(isSkeinStarted)
        XCTAssertThrowsError(try nonisolatedGet(Service.self)) { XCTAssertEqual($0 as? SkeinError, .notStarted) }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await TimeLimit.run { for caller in callers { await caller.value } }
        let values = await recorder.values
        XCTAssertEqual(values, ["disposed", "returned", "returned", "returned"])
    }

    @MainActor func testStartingAgainDoesNotWaitForTheApplicationThatIsClosing() async throws {
        let gate = LifecycleTestGate()
        let recorder = LifecycleTestRecorder()
        try startSlowlyClosing(gate, recorder)
        let first = Task {
            await stopSkeinAndClose()
            await recorder.append("first returned")
        }
        await gate.waitForArrivals(1)
        try startSkein {
            module {
                nonisolatedSingle(Service.self, onClose: { _ in await recorder.append("replacement disposed") }, provider: { _ in Service() })
            }
        }
        _ = try nonisolatedGet(Service.self)
        // Closes the replacement at once, then also waits for the application that is still closing.
        let second = Task {
            await stopSkeinAndClose()
            await recorder.append("second returned")
        }
        try await Task.sleep(for: .milliseconds(20))
        let beforeOpening = await recorder.values
        XCTAssertEqual(beforeOpening, ["replacement disposed"])
        await gate.open()
        try await TimeLimit.run {
            await first.value
            await second.value
        }
        let values = await recorder.values
        XCTAssertEqual(values.prefix(2), ["replacement disposed", "disposed"])
        XCTAssertEqual(values.count, 4)
    }

    @MainActor func testClosingAfterStoppingAValidatedStartupWaitsForItsDisposal() async throws {
        let gate = LifecycleTestGate()
        let recorder = LifecycleTestRecorder()
        let startup = Task { @MainActor in
            try await startSkein(validation: .declaredRoots) {
                module {
                    actorSingle(
                        Service.self,
                        isolatedTo: LifecycleTestActor.self,
                        onClose: { @LifecycleTestActor _ in await recorder.append("disposed") },
                        provider: { @LifecycleTestActor _ in
                            await gate.wait()
                            return Service()
                        }
                    ).root(.eager)
                }
            }
        }
        await gate.waitForArrivals(1)
        stopSkein()
        let closing = Task {
            await stopSkeinAndClose()
            await recorder.append("returned")
        }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await TimeLimit.run { await closing.value }
        let values = await recorder.values
        XCTAssertEqual(values, ["disposed", "returned"])
        let result = await startup.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
    }

    @MainActor func testCallerWaitsWhenADisposerStoppedTheApplication() async throws {
        let gate = LifecycleTestGate()
        let recorder = LifecycleTestRecorder()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(
                    Service.self,
                    onClose: { _ in
                        await stopSkeinAndClose()
                        await gate.wait()
                        await recorder.append("disposed")
                    },
                    provider: { _ in Service() }
                )
            }
        }
        installForTesting(application)
        _ = try application.nonisolatedGet(Service.self)
        let closing = Task { await application.close() }
        await gate.waitForArrivals(1)
        let caller = Task {
            await stopSkeinAndClose()
            await recorder.append("returned")
        }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await TimeLimit.run {
            await closing.value
            await caller.value
        }
        let values = await recorder.values
        XCTAssertEqual(values, ["disposed", "returned"])
    }

    @MainActor private func installForTesting(_ application: SkeinApplication) {
        GlobalSkein.lock.withLock { GlobalSkein.state = .started(application) }
    }

    @MainActor private func startSlowlyClosing(_ gate: LifecycleTestGate, _ recorder: LifecycleTestRecorder) throws {
        try startSkein {
            module {
                nonisolatedSingle(
                    Service.self,
                    onClose: { _ in
                        await gate.wait()
                        await recorder.append("disposed")
                    },
                    provider: { _ in Service() }
                )
            }
        }
        _ = try nonisolatedGet(Service.self)
    }
}
