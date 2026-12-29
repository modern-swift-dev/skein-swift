import Skein
import XCTest

/// A disposer finishes its asynchronous work even when the task that closes its owner is cancelled.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class DisposalCancellationTests: XCTestCase {
    private enum Session: SkeinScope {}
    private final class Service: Sendable {}

    override func tearDown() async throws {
        await stopSkeinAndClose()
    }

    func testApplicationClosedByACancelledTask() async throws {
        let recorder = LifecycleTestRecorder()
        let application = try await SkeinApplication {
            module { nonisolatedSingle(Service.self, onClose: { await Self.flush($0, recorder) }, provider: { _ in Service() }) }
        }
        _ = try application.nonisolatedGet(Service.self)
        try await Self.inCancelledTask { await application.close() }
        await Self.assertFlushed(recorder)
    }

    func testScopeClosedByACancelledTask() async throws {
        let recorder = LifecycleTestRecorder()
        let application = try await SkeinApplication {
            module {
                nonisolatedScoped(Session.self, Service.self, onClose: { await Self.flush($0, recorder) }, provider: { _ in Service() })
            }
        }
        let scope = try await application.createScope(Session.self, id: 1)
        _ = try scope.nonisolatedGet(Service.self)
        try await Self.inCancelledTask { await scope.close() }
        await Self.assertFlushed(recorder)
        await application.close()
    }

    @MainActor func testCancelledValidatedStartup() async throws {
        let recorder = LifecycleTestRecorder()
        let gate = LifecycleTestGate()
        let startup = Task { @MainActor in
            _ = try await SkeinApplication(validation: .declaredRoots) { Self.eagerModule(gate, recorder) }
        }
        await gate.waitForArrivals(1)
        startup.cancel()
        await gate.open()
        let result = try await TimeLimit.run { await startup.result }
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        await Self.assertFlushed(recorder)
    }

    @MainActor func testStoppedValidatedStartup() async throws {
        await stopSkeinAndClose()
        let recorder = LifecycleTestRecorder()
        let gate = LifecycleTestGate()
        let startup = Task { @MainActor in
            try await startSkein(validation: .declaredRoots) { Self.eagerModule(gate, recorder) }
        }
        await gate.waitForArrivals(1)
        let stopping = Task { await stopSkeinAndClose() }
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        try await TimeLimit.run { await stopping.value }
        await Self.assertFlushed(recorder)
        _ = await startup.result
    }

    @MainActor private static func eagerModule(_ gate: LifecycleTestGate, _ recorder: LifecycleTestRecorder) -> Module {
        module {
            actorSingle(
                Service.self,
                isolatedTo: LifecycleTestActor.self,
                onClose: { @LifecycleTestActor in await flush($0, recorder) },
                provider: { @LifecycleTestActor _ in
                    await gate.wait()
                    return Service()
                }
            ).root(.eager)
        }
    }

    /// Stands for a disposer that writes a file or calls a server.
    private static func flush(_: Service, _ recorder: LifecycleTestRecorder) async {
        do {
            try await Task.sleep(for: .milliseconds(10))
            await recorder.append(Task.isCancelled ? "cancelled" : "flushed")
        } catch {
            await recorder.append("\(error)")
        }
    }

    private static func inCancelledTask(_ close: @escaping @Sendable () async -> Void) async throws {
        try await TimeLimit.run {
            await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                XCTAssertTrue(Task.isCancelled)
                await close()
            }.value
        }
    }

    /// Fails when the closing caller returned before the disposer had finished.
    private static func assertFlushed(_ recorder: LifecycleTestRecorder, file: StaticString = #filePath, line: UInt = #line) async {
        let values = await recorder.values
        XCTAssertEqual(values, ["flushed"], file: file, line: line)
    }
}
