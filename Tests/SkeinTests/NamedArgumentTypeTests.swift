import Skein
import XCTest

/// `as:` names the argument type that selects an assisted binding, which Swift 6 loses for `any P` values.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
@MainActor final class NamedArgumentTypeTests: XCTestCase {
    private protocol Session: Sendable {}
    private struct LiveSession: Session {}
    /// Not `Sendable`, so only MainActor factories can receive it.
    private protocol Screen {}
    private final class LiveScreen: Screen {}

    private struct Presenter: Sendable { let source: String }
    private struct Worker: Sendable { let source: String }
    private struct Job: Sendable { let source: String }
    private struct Page: Sendable { let source: String }

    private enum Flow: SkeinScope {}

    override func tearDown() async throws {
        await stopSkeinAndClose()
    }

    private static func features() -> Module {
        module {
            factory(Presenter.self, arguments: (any Session).self, provider: { _, _ in Presenter(source: "protocol") })
            factory(Presenter.self, arguments: LiveSession.self, provider: { _, _ in Presenter(source: "concrete") })
            factory(Page.self, arguments: (any Screen).self, provider: { _, _ in Page(source: "protocol") })
            factory(Page.self, arguments: LiveScreen.self, provider: { _, _ in Page(source: "concrete") })
            nonisolatedFactory(Worker.self, arguments: (any Session).self, provider: { _, _ in Worker(source: "protocol") })
            nonisolatedFactory(Worker.self, arguments: LiveSession.self, provider: { _, _ in Worker(source: "concrete") })
            actorFactory(
                Job.self, arguments: (any Session).self, isolatedTo: LifecycleTestActor.self,
                provider: { @LifecycleTestActor _, _ in Job(source: "protocol") }
            )
            actorFactory(
                Job.self, arguments: LiveSession.self, isolatedTo: LifecycleTestActor.self,
                provider: { @LifecycleTestActor _, _ in Job(source: "concrete") }
            )
        }
    }

    func testApplication() async throws {
        let application = try SkeinApplication { Self.features() }
        let session: any Session = LiveSession()
        let screen: any Screen = LiveScreen()
        XCTAssertEqual(try application.get(Presenter.self, arguments: session, as: (any Session).self).source, "protocol")
        XCTAssertEqual(try application.get(Presenter.self, arguments: LiveSession(), as: LiveSession.self).source, "concrete")
        XCTAssertEqual(try application.get(Page.self, arguments: screen, as: (any Screen).self).source, "protocol")
        // A concrete value reaches the protocol's binding too.
        XCTAssertEqual(try application.get(Page.self, arguments: LiveScreen(), as: (any Screen).self).source, "protocol")
        XCTAssertEqual(try application.nonisolatedGet(Worker.self, arguments: session, as: (any Session).self).source, "protocol")
        // A MainActor caller may also reach a nonisolated binding when the arguments are Sendable.
        XCTAssertEqual(try application.get(Worker.self, arguments: session, as: (any Session).self).source, "protocol")
        let job = try await application.actorGet(Job.self, arguments: session, as: (any Session).self)
        XCTAssertEqual(job.source, "protocol")
        await application.close()
    }

    func testScope() async throws {
        let application = try SkeinApplication { Self.features() }
        let scope = try application.createScope(Flow.self, id: 1)
        let session: any Session = LiveSession()
        let screen: any Screen = LiveScreen()
        XCTAssertEqual(try scope.get(Presenter.self, arguments: session, as: (any Session).self).source, "protocol")
        XCTAssertEqual(try scope.get(Page.self, arguments: screen, as: (any Screen).self).source, "protocol")
        XCTAssertEqual(try scope.nonisolatedGet(Worker.self, arguments: session, as: (any Session).self).source, "protocol")
        let job = try await scope.actorGet(Job.self, arguments: session, as: (any Session).self)
        XCTAssertEqual(job.source, "protocol")
        await application.close()
    }

    func testGlobal() async throws {
        try startSkein { Self.features() }
        let session: any Session = LiveSession()
        let screen: any Screen = LiveScreen()
        XCTAssertEqual(try get(Presenter.self, arguments: session, as: (any Session).self).source, "protocol")
        XCTAssertEqual(try get(Page.self, arguments: screen, as: (any Screen).self).source, "protocol")
        XCTAssertEqual(try nonisolatedGet(Worker.self, arguments: session, as: (any Session).self).source, "protocol")
        let job = try await actorGet(Job.self, arguments: session, as: (any Session).self)
        XCTAssertEqual(job.source, "protocol")
    }

    func testServiceAndQualifierAreInferredAndSelected() async throws {
        let application = try SkeinApplication {
            module {
                factory(Presenter.self, arguments: (any Session).self, qualifier: PrimaryQualifier.primary, provider: { _, _ in
                    Presenter(source: "qualified")
                })
            }
        }
        let presenter: Presenter = try application.get(
            arguments: LiveSession(), as: (any Session).self, qualifier: PrimaryQualifier.primary
        )
        XCTAssertEqual(presenter.source, "qualified")
        await application.close()
    }

    func testMissingArgumentTypeReportsTheRegisteredOnes() async throws {
        let application = try SkeinApplication {
            module {
                factory(Presenter.self, arguments: (any Session).self, provider: { _, _ in Presenter(source: "") })
                factory(Presenter.self, arguments: Int.self, provider: { _, _ in Presenter(source: "") })
                factory(Presenter.self, arguments: Bool.self, qualifier: PrimaryQualifier.primary, provider: { _, _ in Presenter(source: "") })
                factory(Page.self, provider: { _ in Page(source: "") })
            }
        }
        let error = try XCTUnwrap(assistedFailure { try application.get(Presenter.self, arguments: LiveSession()) })
        XCTAssertEqual(error.underlying as? SkeinError, .missingBinding(type: String(reflecting: Presenter.self), qualifier: nil))
        XCTAssertEqual(error.path.last?.argumentType, String(reflecting: LiveSession.self))
        XCTAssertEqual(error.registeredArgumentTypes, [String(reflecting: Int.self), String(reflecting: (any Session).self)].sorted())
        // Forgetting the arguments altogether is reported the same way.
        let plain = try XCTUnwrap(assistedFailure { try application.get(Presenter.self) })
        XCTAssertEqual(plain.registeredArgumentTypes, error.registeredArgumentTypes)
        // A service without assisted bindings has nothing to list.
        let page = try XCTUnwrap(assistedFailure { try application.get(Page.self, arguments: 1) })
        XCTAssertEqual(page.registeredArgumentTypes, [])
        await application.close()
    }

    private func assistedFailure(_ resolve: () throws -> some Any) -> SkeinResolutionError? {
        do {
            _ = try resolve()
            return nil
        } catch {
            return error as? SkeinResolutionError
        }
    }
}
