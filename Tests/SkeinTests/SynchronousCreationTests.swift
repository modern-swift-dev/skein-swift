import Foundation
import Skein
import XCTest

/// Pins that synchronous providers run without holding a lock: other bindings resolve while another
/// thread runs a provider, each service is still created once, a cycle between threads fails instead
/// of deadlocking, and closing waits for creations already in progress.
@MainActor final class SynchronousCreationTests: XCTestCase {
    private enum SessionScope: SkeinScope {}

    private final class Slow: Sendable {}
    private final class Fast: Sendable {}
    private final class CycleX: Sendable {}
    private final class CycleY: Sendable {}

    /// Holds a provider on its thread until the test releases it, or for at most two seconds.
    private final class ProviderLatch: Sendable {
        let entered = LockedCounter()
        let timedOut = LockedCounter()
        private let semaphore = DispatchSemaphore(value: 0)

        func hold() {
            entered.increment()
            if semaphore.wait(timeout: .now() + 2) == .timedOut {
                timedOut.increment()
            }
        }

        func release() {
            semaphore.signal()
        }

        func waitUntilEntered() async throws {
            while entered.value == 0 {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    /// Records the identities of resolved services from several threads.
    private final class Identities: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [ObjectIdentifier] = []

        var values: [ObjectIdentifier] {
            lock.withLock { stored }
        }

        func append(_ object: AnyObject) {
            lock.withLock { stored.append(ObjectIdentifier(object)) }
        }
    }

    /// Records the underlying errors of failed resolutions from several threads.
    private final class Failures: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [SkeinError?] = []

        var values: [SkeinError?] {
            lock.withLock { stored }
        }

        func append(_ error: any Error) {
            lock.withLock { stored.append((error as? SkeinResolutionError)?.underlying as? SkeinError) }
        }
    }

    func testUnrelatedFactoryResolvesWhileAnotherThreadRunsAFactoryProvider() async throws {
        let latch = ProviderLatch()
        let application = try SkeinApplication {
            module {
                nonisolatedFactory(Slow.self) { _ in
                    latch.hold()
                    return Slow()
                }
                nonisolatedFactory(Fast.self) { _ in Fast() }
            }
        }

        try await assertResolves(
            latch: latch,
            whileAnotherThreadRuns: { _ = try application.nonisolatedGet(Slow.self) },
            resolve: { _ = try application.nonisolatedGet(Fast.self) }
        )
        await application.close()
    }

    func testUnrelatedSingleResolvesWhileAnotherThreadRunsASingleProvider() async throws {
        let latch = ProviderLatch()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Slow.self) { _ in
                    latch.hold()
                    return Slow()
                }
                single(Fast.self) { _ in Fast() }
            }
        }

        try await assertResolves(
            latch: latch,
            whileAnotherThreadRuns: { _ = try application.nonisolatedGet(Slow.self) },
            resolve: { _ = try application.get(Fast.self) }
        )
        await application.close()
    }

    func testUnrelatedScopedServiceResolvesWhileAnotherThreadCreatesOneInTheSameScope() async throws {
        let latch = ProviderLatch()
        let application = try SkeinApplication {
            module {
                nonisolatedScoped(SessionScope.self, Slow.self) { _ in
                    latch.hold()
                    return Slow()
                }
                nonisolatedScoped(SessionScope.self, Fast.self) { _ in Fast() }
            }
        }
        let scope = try application.createScope(SessionScope.self, id: 1)

        try await assertResolves(
            latch: latch,
            whileAnotherThreadRuns: { _ = try scope.nonisolatedGet(Slow.self) },
            resolve: { _ = try scope.nonisolatedGet(Fast.self) }
        )
        await application.close()
    }

    func testConcurrentResolutionsOfOneSingleShareOneCreation() async throws {
        let latch = ProviderLatch()
        let creations = LockedCounter()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Slow.self) { _ in
                    creations.increment()
                    latch.hold()
                    return Slow()
                }
            }
        }
        let identities = Identities()
        let finished = expectation(description: "both resolutions finished")
        finished.expectedFulfillmentCount = 2
        let resolve: @Sendable () -> Void = {
            if let service = try? application.nonisolatedGet(Slow.self) {
                identities.append(service)
            }
            finished.fulfill()
        }

        Thread.detachNewThread(resolve)
        try await latch.waitUntilEntered()
        Thread.detachNewThread(resolve)
        // Lets the second thread start waiting for the first thread's creation.
        try await Task.sleep(for: .milliseconds(50))
        latch.release()
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertEqual(creations.value, 1)
        XCTAssertEqual(identities.values.count, 2)
        XCTAssertEqual(Set(identities.values).count, 1)
        XCTAssertEqual(latch.timedOut.value, 0)
        await application.close()
    }

    func testCycleBetweenTwoThreadsFailsInsteadOfDeadlocking() async throws {
        let arrivals = LockedCounter()
        // Holds each provider until both threads are inside one, so each owns one side of the cycle.
        let rendezvous: @Sendable () -> Void = {
            arrivals.increment()
            let deadline = Date().addingTimeInterval(2)
            while arrivals.value < 2, Date() < deadline {
                usleep(1000)
            }
        }
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(CycleX.self) { resolver in
                    rendezvous()
                    _ = try resolver.nonisolatedGet(CycleY.self)
                    return CycleX()
                }
                nonisolatedSingle(CycleY.self) { resolver in
                    rendezvous()
                    _ = try resolver.nonisolatedGet(CycleX.self)
                    return CycleY()
                }
            }
        }
        let failures = Failures()
        let finished = expectation(description: "both resolutions finished")
        finished.expectedFulfillmentCount = 2

        Thread.detachNewThread {
            do {
                _ = try application.nonisolatedGet(CycleX.self)
            } catch {
                failures.append(error)
            }
            finished.fulfill()
        }
        Thread.detachNewThread {
            do {
                _ = try application.nonisolatedGet(CycleY.self)
            } catch {
                failures.append(error)
            }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertEqual(failures.values.count, 2)
        for failure in failures.values {
            guard case .circularDependency = failure else {
                return XCTFail("Expected circularDependency, got \(String(describing: failure))")
            }
        }
        await application.close()
    }

    func testClosingTheApplicationDisposesASingleWhoseCreationWasInProgress() async throws {
        let latch = ProviderLatch()
        let disposals = LockedCounter()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Slow.self, onClose: { _ in disposals.increment() }, provider: { _ in
                    latch.hold()
                    return Slow()
                })
            }
        }

        try await assertClosingWaitsForTheCreation(
            latch: latch,
            disposals: disposals,
            resolve: { _ = try application.nonisolatedGet(Slow.self) },
            close: { await application.close() }
        )
    }

    func testClosingAScopeDisposesAScopedServiceWhoseCreationWasInProgress() async throws {
        let latch = ProviderLatch()
        let disposals = LockedCounter()
        let application = try SkeinApplication {
            module {
                nonisolatedScoped(SessionScope.self, Slow.self, onClose: { _ in disposals.increment() }, provider: { _ in
                    latch.hold()
                    return Slow()
                })
            }
        }
        let scope = try application.createScope(SessionScope.self, id: 1)

        try await assertClosingWaitsForTheCreation(
            latch: latch,
            disposals: disposals,
            resolve: { _ = try scope.nonisolatedGet(Slow.self) },
            close: { await scope.close() }
        )
        await application.close()
    }

    /// Runs `slow` on another thread until its provider holds `latch`, then runs `fast`, which must
    /// not wait for the held provider.
    private func assertResolves(
        latch: ProviderLatch,
        whileAnotherThreadRuns slow: @escaping @Sendable () throws -> Void,
        resolve fast: () throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let finished = expectation(description: "slow resolution finished")
        Thread.detachNewThread {
            try? slow()
            finished.fulfill()
        }
        try await latch.waitUntilEntered()

        try fast()
        latch.release()
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertEqual(latch.timedOut.value, 0, "The resolution waited for another thread's provider", file: file, line: line)
    }

    /// Starts `resolve` on another thread, closes while its provider holds `latch`, and checks that
    /// closing waits for the creation and then disposes of its service.
    private func assertClosingWaitsForTheCreation(
        latch: ProviderLatch,
        disposals: LockedCounter,
        resolve: @escaping @Sendable () throws -> Void,
        close: @escaping @MainActor @Sendable () async -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let resolved = LockedCounter()
        let finished = expectation(description: "resolution finished")
        Thread.detachNewThread {
            if (try? resolve()) != nil {
                resolved.increment()
            }
            finished.fulfill()
        }
        try await latch.waitUntilEntered()

        let closed = LockedCounter()
        let closing = Task { @MainActor in
            await close()
            closed.increment()
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(closed.value, 0, "Closing finished while a creation was in progress", file: file, line: line)

        latch.release()
        await closing.value
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertEqual(resolved.value, 1, "The creation in progress did not return its service", file: file, line: line)
        XCTAssertEqual(disposals.value, 1, "The service created while closing was not disposed", file: file, line: line)
        XCTAssertEqual(latch.timedOut.value, 0, file: file, line: line)
    }
}
