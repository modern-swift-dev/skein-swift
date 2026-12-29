import Skein
import XCTest

/// Applications and scopes are told apart by identity, never by an address that can be reused.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class OwnerIdentityTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class Service: Sendable {}
    private final class ScopedService: Sendable {}

    /// Enough rounds for the allocator to give a new owner the address of a freed one.
    private let rounds = 50

    func testApplicationCreatedInATaskStartedByAnEarlierDisposerIsDisposed() async throws {
        let disposals = LockedCounter()
        for _ in 0 ..< rounds {
            let started = LockedValue<Task<Void, Error>>()
            let released = LifecycleTestGate()
            do {
                let earlier = try await Self.makeApplication { _ in
                    started.value = Task {
                        await released.wait()
                        let next = try await Self.makeApplication { _ in disposals.increment() }
                        _ = try next.nonisolatedGet(Service.self)
                        await next.close()
                    }
                }
                _ = try earlier.nonisolatedGet(Service.self)
                await earlier.close()
            }
            await released.open()
            try await started.value?.value
        }
        XCTAssertEqual(disposals.value, rounds)
    }

    func testScopeCreatedInATaskStartedByAnEarlierDisposerIsDisposed() async throws {
        let disposals = LockedCounter()
        let started = LockedValue<Task<Void, Error>>()
        let released = LockedValue<LifecycleTestGate>()
        let owner = LockedValue<SkeinApplication>()
        let application = try await SkeinApplication {
            module {
                nonisolatedScoped(Session.self, Service.self, onClose: { _ in
                    disposals.increment()
                    guard let gate = released.value else {
                        return
                    }
                    released.value = nil
                    started.value = Task {
                        await gate.wait()
                        let next = try await owner.value?.createScope(Session.self, id: 1)
                        _ = try next?.nonisolatedGet(Service.self)
                        await next?.close()
                    }
                }, provider: { _ in Service() })
            }
        }
        owner.value = application
        for _ in 0 ..< rounds {
            let gate = LifecycleTestGate()
            released.value = gate
            do {
                let earlier = try await application.createScope(Session.self, id: 0)
                _ = try earlier.nonisolatedGet(Service.self)
                await earlier.close()
            }
            await gate.open()
            try await started.value?.value
        }
        owner.value = nil
        XCTAssertEqual(disposals.value, rounds * 2)
        await application.close()
    }

    func testTaskStartedByAScopedProviderResolvesTheServiceInALaterScope() async throws {
        let started = LockedValue<Task<Void, Error>>()
        let gate = LockedValue<LifecycleTestGate>()
        let owner = LockedValue<SkeinApplication>()
        let application = try await SkeinApplication {
            module {
                nonisolatedScoped(Session.self, Service.self) { _ in
                    if let current = gate.value {
                        gate.value = nil
                        started.value = Task {
                            await current.wait()
                            let next = try await owner.value?.createScope(Session.self, id: 1)
                            _ = try next?.nonisolatedGet(Service.self)
                            await next?.close()
                        }
                    }
                    return Service()
                }
            }
        }
        owner.value = application
        for _ in 0 ..< rounds {
            let current = LifecycleTestGate()
            gate.value = current
            do {
                let earlier = try await application.createScope(Session.self, id: 0)
                _ = try earlier.nonisolatedGet(Service.self)
                await earlier.close()
            }
            await current.open()
            try await started.value?.value
        }
        owner.value = nil
        await application.close()
    }

    func testTaskStartedByADisposerWaitsForItsOwnersDisposalToFinish() async throws {
        let recorder = LifecycleTestRecorder()
        let closing = LifecycleTestGate()
        let started = LockedValue<Task<Void, Never>>()
        let owner = LockedValue<SkeinApplication>()
        let application = try await Self.makeApplication { _ in
            started.value = Task {
                await owner.value?.close()
                await recorder.append("task returned")
            }
            await closing.wait()
            await recorder.append("disposed")
        }
        owner.value = application
        _ = try application.nonisolatedGet(Service.self)
        let close = Task { await application.close() }
        await closing.waitForArrivals(1)
        // Gives a task that wrongly returns early the time to do so.
        try await Task.sleep(for: .milliseconds(50))
        await closing.open()
        try await TimeLimit.run {
            await close.value
            await started.value?.value
        }
        let values = await recorder.values
        XCTAssertEqual(values, ["disposed", "task returned"])
        owner.value = nil
    }

    func testDisposerCanAwaitItsOwnOwnersClose() async throws {
        let owner = LockedValue<SkeinApplication>()
        let scope = LockedValue<SkeinScopeInstance<Session>>()
        let disposals = LockedCounter()
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(Service.self, onClose: { _ in
                    await owner.value?.close()
                    disposals.increment()
                }, provider: { _ in Service() })
                nonisolatedScoped(Session.self, ScopedService.self, onClose: { _ in
                    await scope.value?.close()
                    disposals.increment()
                }, provider: { _ in ScopedService() })
            }
        }
        owner.value = application
        let created = try await application.createScope(Session.self, id: 1)
        scope.value = created
        _ = try application.nonisolatedGet(Service.self)
        _ = try created.nonisolatedGet(ScopedService.self)
        try await TimeLimit.run {
            await created.close()
            await application.close()
        }
        XCTAssertEqual(disposals.value, 2)
        owner.value = nil
        scope.value = nil
    }

    private static func makeApplication(
        onClose: @escaping @Sendable (Service) async -> Void
    ) async throws -> SkeinApplication {
        try await SkeinApplication {
            module { nonisolatedSingle(Service.self, onClose: onClose, provider: { _ in Service() }) }
        }
    }
}
