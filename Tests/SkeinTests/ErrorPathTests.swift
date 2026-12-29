import Skein
import XCTest

/// Every resolution failure says which binding failed and how this caller reached it.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class ErrorPathTests: XCTestCase {
    private final class A: Sendable {}
    private final class B: Sendable {}
    private final class Shared: Sendable {}
    private final class Inner: Sendable {}
    private final class Missing: Sendable {}

    // MARK: Eager roots

    @MainActor func testFailingEagerRootNamesTheRoot() async throws {
        do {
            _ = try await SkeinApplication(validation: .declaredRoots) {
                module {
                    nonisolatedSingle(A.self, fileID: "root", line: 7) { _ in throw ProviderFailure.failed }.root(.eager)
                }
            }
            XCTFail("Expected eager startup to fail")
        } catch {
            let error = try XCTUnwrap(error as? SkeinResolutionError, "\(error)")
            XCTAssertTrue(error.underlying is ProviderFailure)
            XCTAssertEqual(error.path, [SkeinResolutionFrame(
                type: String(reflecting: A.self), qualifier: nil, argumentType: nil,
                registration: SkeinSourceLocation(fileID: "root", line: 7)
            )])
        }
    }

    @MainActor func testFailingDependencyOfAnEagerRootListsBoth() async throws {
        do {
            _ = try await SkeinApplication(validation: .declaredRoots) {
                module {
                    actorSingle(A.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                        _ = try await resolver.actorGet(Missing.self)
                        return A()
                    }.root(.eager)
                }
            }
            XCTFail("Expected eager startup to fail")
        } catch {
            assertPath(error, [A.self, Missing.self])
        }
    }

    // MARK: Shared creations

    @MainActor func testCancelledStartupThrowsABareErrorFromANestedProvider() async throws {
        let startup = Task { @MainActor in
            _ = try await SkeinApplication(validation: .declaredRoots) {
                module {
                    nonisolatedFactory(B.self) { _ in
                        withUnsafeCurrentTask { $0?.cancel() }
                        try Task.checkCancellation()
                        return B()
                    }
                    factory(A.self) { resolver in
                        _ = try resolver.nonisolatedGet(B.self)
                        return A()
                    }.root(.eager)
                }
            }
        }
        let result = await startup.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
    }

    func testCancelledCallerGetsABareErrorFromANestedProvider() async throws {
        let application = try await SkeinApplication {
            module {
                nonisolatedFactory(B.self) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    try Task.checkCancellation()
                    return B()
                }
                nonisolatedFactory(A.self) { resolver in
                    _ = try resolver.nonisolatedGet(B.self)
                    return A()
                }
            }
        }
        let caller = Task { _ = try await application.actorGet(A.self) }
        let result = await caller.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        await application.close()
    }

    func testEachCallerOfASharedCreationGetsItsOwnPath() async throws {
        let gate = LifecycleTestGate()
        let application = try await sharingApplication { resolver in
            await gate.wait()
            _ = try await resolver.actorGet(Missing.self)
            return Inner()
        }
        let first = Task { _ = try await application.actorGet(A.self) }
        await gate.waitForArrivals(1)
        let second = Task { _ = try await application.actorGet(B.self) }
        let direct = Task { _ = try await application.actorGet(Shared.self) }
        let inner = Task { _ = try await application.actorGet(Inner.self) }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await assertFailure(first, [A.self, Shared.self, Inner.self, Missing.self])
        try await assertFailure(second, [B.self, Shared.self, Inner.self, Missing.self])
        try await assertFailure(direct, [Shared.self, Inner.self, Missing.self])
        try await assertFailure(inner, [Inner.self, Missing.self])
        await application.close()
    }

    func testProviderErrorOfASharedCreation() async throws {
        let gate = LifecycleTestGate()
        let application = try await sharingApplication { _ in
            await gate.wait()
            throw ProviderFailure.failed
        }
        let first = Task { _ = try await application.actorGet(A.self) }
        await gate.waitForArrivals(1)
        let second = Task { _ = try await application.actorGet(B.self) }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await assertFailure(first, [A.self, Shared.self, Inner.self])
        try await assertFailure(second, [B.self, Shared.self, Inner.self])
        await application.close()
    }

    func testMissingArgumentTypeInASharedCreationKeepsTheRegisteredOnes() async throws {
        let application = try await SkeinApplication {
            module {
                nonisolatedFactory(Missing.self, arguments: Int.self) { _, _ in Missing() }
                actorSingle(Shared.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Missing.self)
                    return Shared()
                }
                actorFactory(A.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Shared.self)
                    return A()
                }
            }
        }
        do {
            _ = try await application.actorGet(A.self)
            XCTFail("Expected a missing binding")
        } catch {
            assertPath(error, [A.self, Shared.self, Missing.self])
            XCTAssertEqual((error as? SkeinResolutionError)?.registeredArgumentTypes, [String(reflecting: Int.self)])
        }
        await application.close()
    }

    /// An error that a provider kept from an unrelated resolution is not given a path it never took.
    func testUnrelatedResolutionErrorIsKeptAsItIs() async throws {
        let unrelated = SkeinResolutionError(
            underlying: ProviderFailure.failed,
            path: [SkeinResolutionFrame(type: "Elsewhere", qualifier: nil, argumentType: nil, registration: nil)]
        )
        let application = try await sharingApplication { _ in throw unrelated }
        do {
            _ = try await application.actorGet(A.self)
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual((error as? SkeinResolutionError)?.path, unrelated.path)
        }
        await application.close()
    }

    // MARK: Cycles

    func testCycleBetweenThreadsListsTheBindingsBetweenTheSingles() async throws {
        let bothStarted = Rendezvous()
        let application = try await SkeinApplication {
            module {
                nonisolatedSingle(A.self) { resolver in
                    bothStarted.arriveAndWait()
                    _ = try resolver.nonisolatedGet(Inner.self)
                    return A()
                }
                nonisolatedFactory(Inner.self) { resolver in
                    _ = try resolver.nonisolatedGet(B.self)
                    return Inner()
                }
                nonisolatedSingle(B.self) { resolver in
                    bothStarted.arriveAndWait()
                    _ = try resolver.nonisolatedGet(Shared.self)
                    return B()
                }
                nonisolatedFactory(Shared.self) { resolver in
                    _ = try resolver.nonisolatedGet(A.self)
                    return Shared()
                }
            }
        }
        async let first = Self.failureOnThread { _ = try application.nonisolatedGet(A.self) }
        async let second = Self.failureOnThread { _ = try application.nonisolatedGet(B.self) }
        let paths = await [first, second].compactMap { error -> [String]? in
            guard case let .circularDependency(path) = (error as? SkeinResolutionError)?.underlying as? SkeinError else {
                return nil
            }
            return path
        }
        // The other thread fails too, either because of the same loop or because its dependency did.
        XCTAssertEqual(paths.count, 2)
        let loop = Self.names([A.self, Inner.self, B.self, Shared.self])
        for path in paths {
            let start = try XCTUnwrap(loop.firstIndex(of: path[0]), "\(path)")
            XCTAssertEqual(path, Array(loop[start...] + loop[...start]))
        }
        await application.close()
    }

    func testCycleBetweenCustomActorCreationsListsTheFactoriesBetweenThem() async throws {
        let gate = LifecycleTestGate()
        let application = try await SkeinApplication {
            module {
                actorSingle(A.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    await gate.wait()
                    _ = try await resolver.actorGet(Inner.self)
                    return A()
                }
                actorFactory(Inner.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(B.self)
                    return Inner()
                }
                actorSingle(B.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    await gate.wait()
                    _ = try await resolver.actorGet(Shared.self)
                    return B()
                }
                actorFactory(Shared.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(A.self)
                    return Shared()
                }
            }
        }
        let first = Task { _ = try await application.actorGet(A.self) }
        let second = Task { _ = try await application.actorGet(B.self) }
        await gate.waitForArrivals(2)
        await gate.open()
        let results = try await TimeLimit.run { await [first.result, second.result] }
        let loop = Self.names([A.self, Inner.self, B.self, Shared.self])
        for result in results {
            XCTAssertThrowsError(try result.get()) {
                guard case let .circularDependency(path) = ($0 as? SkeinResolutionError)?.underlying as? SkeinError,
                      let start = loop.firstIndex(where: { $0 == path.first }) else {
                    return XCTFail("\($0)")
                }
                XCTAssertEqual(path, Array(loop[start...] + loop[...start]))
            }
        }
        await application.close()
    }

    // MARK: Actor mismatches

    @MainActor func testActorMismatchNamesTheActorAndTheClosure() {
        assertMismatch(actual: "Swift.MainActor, in the provider") {
            actorSingle(A.self, isolatedTo: LifecycleTestActor.self) { @MainActor _ in A() }
        }
        assertMismatch(actual: "Swift.MainActor, in the disposer") {
            actorSingle(
                A.self, isolatedTo: LifecycleTestActor.self,
                onClose: { @MainActor _ in }, provider: { @LifecycleTestActor _ in A() }
            )
        }
        assertMismatch(actual: "nonisolated, in the provider") {
            actorFactory(A.self, isolatedTo: LifecycleTestActor.self, using: { @Sendable in A() })
        }
        assertMismatch(actual: "Swift.MainActor, in the provider") {
            actorFactory(A.self, arguments: Int.self, isolatedTo: LifecycleTestActor.self, using: { @MainActor (_: Int) in A() })
        }
    }

    // MARK: Helpers

    /// `A` and `B` both need `Shared`, which needs `Inner`.
    private func sharingApplication(
        inner: @escaping @LifecycleTestActor @Sendable (any Resolver) async throws -> Inner
    ) async throws -> SkeinApplication {
        try await SkeinApplication {
            module {
                actorFactory(A.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Shared.self)
                    return A()
                }
                actorFactory(B.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Shared.self)
                    return B()
                }
                actorSingle(Shared.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver in
                    _ = try await resolver.actorGet(Inner.self)
                    return Shared()
                }
                actorSingle(Inner.self, isolatedTo: LifecycleTestActor.self, provider: inner)
            }
        }
    }

    private func assertFailure(
        _ task: Task<Void, Error>, _ expected: [Any.Type], line: UInt = #line
    ) async throws {
        let result = try await TimeLimit.run { await task.result }
        XCTAssertThrowsError(try result.get(), line: line) { assertPath($0, expected, line: line) }
    }

    private func assertPath(_ error: any Error, _ expected: [Any.Type], line: UInt = #line) {
        let path = (error as? SkeinResolutionError)?.path.map(\.type)
        XCTAssertEqual(path, Self.names(expected), "\(error)", line: line)
    }

    @MainActor private func assertMismatch(actual: String, line: UInt = #line, _ binding: () -> Skein.Binding) {
        XCTAssertThrowsError(try SkeinApplication { module { binding() } }, line: line) {
            XCTAssertEqual($0 as? SkeinError, .actorIsolationMismatch(
                type: String(reflecting: A.self), qualifier: nil,
                expected: String(reflecting: LifecycleTestActor.self), actual: actual
            ), line: line)
        }
    }

    private static func names(_ types: [Any.Type]) -> [String] {
        types.map { String(reflecting: $0) }
    }

    private static func failureOnThread(_ work: @escaping @Sendable () throws -> Void) async -> any Error? {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                do {
                    try work()
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
    }

    /// Lets two threads continue once both have arrived. Later arrivals pass.
    private final class Rendezvous: Sendable {
        private let arrivals = LockedCounter()
        private let bothArrived = DispatchSemaphore(value: 0)

        func arriveAndWait() {
            arrivals.increment()
            if arrivals.value >= 2 {
                bothArrived.signal()
                bothArrived.signal()
            }
            _ = bothArrived.wait(timeout: .now() + 2)
        }
    }
}
