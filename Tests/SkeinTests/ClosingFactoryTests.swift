import Foundation
import Skein
import XCTest

/// Closing waits for factories in progress, whose services may use what closing disposes of.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ClosingFactoryTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class Dependency: Sendable {}
    private final class Service: Sendable {}

    func testClosingWaitsForASynchronousFactoryBeforeDisposing() async throws {
        let disposals = LockedCounter()
        let disposalsSeenByProvider = LockedValue<Int>()
        let entered = LifecycleTestGate()
        let mayFinish = DispatchSemaphore(value: 0)
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Dependency.self, onClose: { _ in disposals.increment() }, provider: { _ in Dependency() })
                nonisolatedFactory(Service.self) { resolver in
                    _ = try resolver.nonisolatedGet(Dependency.self)
                    Task { await entered.wait() }
                    mayFinish.wait()
                    disposalsSeenByProvider.value = disposals.value
                    return Service()
                }
            }
        }
        await entered.open()
        let resolution = Self.onThread { _ = try application.nonisolatedGet(Service.self) }
        await entered.waitForArrivals(1)
        let closing = Task { await application.close() }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(disposals.value, 0)
        mayFinish.signal()
        try await TimeLimit.run { await closing.value }
        XCTAssertEqual(disposalsSeenByProvider.value, 0)
        XCTAssertEqual(disposals.value, 1)
        await assertClosed(.applicationClosed) { try await resolution.value }
    }

    func testClosingCancelsAndAwaitsACustomActorFactory() async throws {
        let recorder = LifecycleTestRecorder()
        let entered = LifecycleTestGate()
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Dependency.self, onClose: { _ in await recorder.append("disposed") }, provider: { _ in Dependency() })
                actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Dependency.self)
                    await entered.open()
                    await entered.wait()
                    try? await Task.sleep(for: .seconds(30))
                    await recorder.append(Task.isCancelled ? "cancelled" : "not cancelled")
                    return Service()
                }
            }
        }
        let resolution = Task { _ = try await application.actorGet(Service.self) }
        await entered.waitForArrivals(1)
        try await TimeLimit.run { await application.close() }
        let values = await recorder.values
        XCTAssertEqual(values, ["cancelled", "disposed"])
        await assertClosed(.applicationClosed) { try await resolution.value }
    }

    func testFactoryRequestedThroughAScopeFailsOnceTheApplicationCloses() async throws {
        let entered = LifecycleTestGate()
        let application = try await SkeinApplication {
            module {
                actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    await entered.open()
                    await entered.wait()
                    try? await Task.sleep(for: .seconds(30))
                    return Service()
                }
            }
        }
        let scope = try await application.createScope(Session.self, id: 1)
        let resolution = Task { _ = try await scope.actorGet(Service.self) }
        await entered.waitForArrivals(1)
        try await TimeLimit.run { await application.close() }
        await assertClosed(.applicationClosed) { try await resolution.value }
    }

    func testCreationsInEveryScopeAreCancelledWhenTheApplicationBeginsClosing() async throws {
        let cancelled = LifecycleTestGate()
        let entered = LifecycleTestGate()
        let disposing = LifecycleTestGate()
        let application = try await SkeinApplication {
            module {
                nonisolatedScoped(Session.self, Dependency.self, onClose: { _ in await disposing.wait() }, provider: { _ in Dependency() })
                actorScoped(Session.self, Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    await entered.open()
                    await entered.wait()
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch {
                        await cancelled.open()
                        await cancelled.wait()
                        throw error
                    }
                    return Service()
                }
            }
        }
        // Scopes close in reverse creation order, so the slow disposer runs before the other scope's turn.
        let waiting = try await application.createScope(Session.self, id: "waiting")
        let slow = try await application.createScope(Session.self, id: "slow")
        _ = try slow.nonisolatedGet(Dependency.self)
        let resolution = Task { _ = try await waiting.actorGet(Service.self) }
        await entered.waitForArrivals(1)
        let closing = Task { await application.close() }
        try await TimeLimit.run {
            await disposing.waitForArrivals(1)
            await cancelled.waitForArrivals(1)
        }
        await assertClosed(.applicationClosed) { try await resolution.value }
        await disposing.open()
        try await TimeLimit.run { await closing.value }
    }

    func testCustomActorFactoryKeepsTheCallersTaskLocalsAndCancellation() async throws {
        let entered = LifecycleTestGate()
        let seen = LockedValue<String>()
        let application = try await SkeinApplication {
            module {
                actorFactory(Service.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _ in
                    seen.value = Request.id
                    await entered.open()
                    await entered.wait()
                    try await Task.sleep(for: .seconds(30))
                    return Service()
                }
            }
        }
        let caller = Task {
            try await Request.$id.withValue("request") { _ = try await application.actorGet(Service.self) }
        }
        await entered.waitForArrivals(1)
        caller.cancel()
        let result = try await TimeLimit.run { await caller.result }
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(seen.value, "request")
        await application.close()
    }

    private enum Request {
        @TaskLocal static var id = "none"
    }

    private static func onThread(_ work: @escaping @Sendable () throws -> Void) -> Task<Void, Error> {
        Task.detached {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread { continuation.resume(with: Swift.Result(catching: work)) }
            }
        }
    }

    private func assertClosed(
        _ expected: SkeinError,
        file: StaticString = #filePath, line: UInt = #line,
        _ resolve: @escaping @Sendable () async throws -> Void
    ) async {
        do {
            try await TimeLimit.run { try await resolve() }
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? SkeinResolutionError)?.underlying as? SkeinError, expected, "\(error)", file: file, line: line)
        }
    }
}
