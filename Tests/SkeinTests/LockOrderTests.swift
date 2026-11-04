import Foundation
import Skein
import XCTest

/// Pins that a root provider which reaches into a scope cannot deadlock with work on that scope.
@MainActor final class LockOrderTests: XCTestCase {
    private enum SessionScope: SkeinScope {}

    private final class RootService: Sendable {}
    private final class RootDependency: Sendable {}
    private final class ScopedService: Sendable {}
    private final class ScopedDependent: Sendable {}

    /// Hands a scope to providers registered before the scope exists.
    private final class ScopeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: SkeinScopeInstance<SessionScope>?

        var scope: SkeinScopeInstance<SessionScope>? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    func testRootProviderReachingIntoAScopeDoesNotDeadlockWithScopedCreation() async throws {
        let rootRunning = DispatchSemaphore(value: 0)
        let scopedRunning = DispatchSemaphore(value: 0)
        let box = ScopeBox()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(RootService.self) { _ in
                    rootRunning.signal()
                    _ = scopedRunning.wait(timeout: .now() + 0.5)
                    _ = try box.scope?.nonisolatedGet(ScopedService.self)
                    return RootService()
                }
                nonisolatedSingle(RootDependency.self) { _ in RootDependency() }
                nonisolatedScoped(SessionScope.self, ScopedService.self) { _ in ScopedService() }
                nonisolatedScoped(SessionScope.self, ScopedDependent.self) { resolver in
                    scopedRunning.signal()
                    _ = rootRunning.wait(timeout: .now() + 0.5)
                    _ = try resolver.nonisolatedGet(RootDependency.self)
                    return ScopedDependent()
                }
            }
        }
        let scope = try application.createScope(SessionScope.self, id: 1)
        box.scope = scope
        let failures = LockedCounter()
        let finished = expectation(description: "both resolutions finished")
        finished.expectedFulfillmentCount = 2

        Thread.detachNewThread {
            do {
                _ = try application.nonisolatedGet(RootService.self)
            } catch {
                failures.increment()
            }
            finished.fulfill()
        }
        Thread.detachNewThread {
            do {
                _ = try scope.nonisolatedGet(ScopedDependent.self)
            } catch {
                failures.increment()
            }
            finished.fulfill()
        }

        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(failures.value, 0)
    }

    func testRootProviderReachingIntoAScopeDoesNotDeadlockWithClosingThatScope() async throws {
        let rootRunning = DispatchSemaphore(value: 0)
        let box = ScopeBox()
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(RootService.self) { _ in
                    rootRunning.signal()
                    // Give the closing scope time to take its own lock first.
                    Thread.sleep(forTimeInterval: 0.3)
                    _ = try? box.scope?.nonisolatedGet(ScopedService.self)
                    return RootService()
                }
                nonisolatedScoped(SessionScope.self, ScopedService.self) { _ in ScopedService() }
            }
        }
        let scope = try application.createScope(SessionScope.self, id: 1)
        box.scope = scope
        let failures = LockedCounter()
        let finished = expectation(description: "resolution and close finished")
        finished.expectedFulfillmentCount = 2

        Thread.detachNewThread {
            do {
                _ = try application.nonisolatedGet(RootService.self)
            } catch {
                failures.increment()
            }
            finished.fulfill()
        }
        Thread.detachNewThread {
            rootRunning.wait()
            Task {
                await scope.close()
                finished.fulfill()
            }
        }

        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(failures.value, 0)
    }
}
