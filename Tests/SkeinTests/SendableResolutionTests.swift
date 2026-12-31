import Skein
import XCTest

/// A service or argument that is not Sendable never crosses an isolation boundary through Skein.
///
/// `any P` and `any P & Sendable` are the same type at run time, so they select the same binding.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
@MainActor final class SendableResolutionTests: XCTestCase {
    private enum Session: SkeinScope {}
    private protocol Counter: AnyObject {}
    private protocol SafeCounter: AnyObject, Sendable {}
    private final class PlainCounter: Counter {}
    private final class SharedCounter: Counter, SafeCounter, Sendable {}
    @MainActor private final class Model {}
    private final class Result: Sendable {}
    private final class NeedsCounter: Sendable {
        init(counter _: any Counter & Sendable) {}
    }

    private typealias SendableCounter = any Counter & Sendable
    fileprivate enum Outer<Value> {
        struct Inner { let value: Value }
    }

    // MARK: Services

    override func tearDown() async throws {
        await stopSkeinAndClose()
    }

    func testServiceRegisteredWithoutSendableIsRefusedToSendableRequests() async throws {
        let application = try SkeinApplication {
            module {
                single((any Counter).self) { _ in PlainCounter() }
                single((any Counter)?.self) { _ in PlainCounter() }
            }
        }
        _ = try application.get((any Counter).self)
        _ = try application.get((any Counter)?.self)

        await assertRefused { _ = try await application.actorGet(SendableCounter.self) }
        await assertRefused { _ = try await application.actorGet(SendableCounter?.self) }
        await assertRefused { _ = try application.get(SendableCounter.self) }
        await assertRefused { let _: SendableCounter = try application.get() }
        let resolver: any Resolver = application
        await assertRefused { _ = try resolver.get(SendableCounter.self) }
        await application.close()
    }

    func testTypeNestedInAGenericTypeIsRefused() async throws {
        let application = try SkeinApplication {
            module { single(Outer<any Counter>.Inner.self) { _ in Outer<any Counter>.Inner(value: PlainCounter()) } }
        }
        await assertRefused { _ = try await application.actorGet(Outer<SendableCounter>.Inner.self) }
        await application.close()
    }

    func testFunctionRegisteredWithoutSendableIsNotFoundBySendableRequests() async throws {
        // Unlike a protocol type, a function type is distinct from its @Sendable form at run time.
        let application = try SkeinApplication {
            module { single((() -> Void).self) { _ in {} } }
        }
        do {
            _ = try await application.actorGet((@Sendable () -> Void).self)
            XCTFail("Expected missingBinding")
        } catch let error as SkeinResolutionError {
            guard case .missingBinding = error.underlying as? SkeinError else {
                return XCTFail("Expected missingBinding, got \(error.underlying)")
            }
        }
        await application.close()
    }

    func testAssistedServiceRegisteredWithoutSendableIsRefused() async throws {
        let application = try SkeinApplication {
            module { factory((any Counter).self, arguments: Int.self, provider: { _, _ in PlainCounter() }) }
        }
        _ = try application.get((any Counter).self, arguments: 1)
        await assertRefused { _ = try await application.actorGet(SendableCounter.self, arguments: 1) }
        await application.close()
    }

    func testScopesRefuseTheSameRequests() async throws {
        let application = try SkeinApplication {
            module {
                scoped(Session.self, (any Counter).self) { _ in PlainCounter() }
                nonisolatedFactory(Result.self, arguments: SendableCounter.self, provider: { _, _ in Result() })
            }
        }
        let scope = try application.createScope(Session.self, id: 1)
        _ = try scope.get((any Counter).self)
        await assertRefused { _ = try await scope.actorGet(SendableCounter.self) }
        await assertRefused { _ = try scope.get(SendableCounter.self) }
        let counter: any Counter = PlainCounter()
        await assertRefused { _ = try scope.get(Result.self, arguments: counter as any Counter) }
        await application.close()
    }

    func testProcessWideResolutionRefusesTheSameRequests() async throws {
        try startSkein {
            module {
                single((any Counter).self) { _ in PlainCounter() }
                nonisolatedFactory(Result.self, arguments: SendableCounter.self, provider: { _, _ in Result() })
            }
        }
        await assertRefused { _ = try await actorGet(SendableCounter.self) }
        await assertRefused { let _: SendableCounter = try get() }
        let counter: any Counter = PlainCounter()
        await assertRefused { _ = try get(Result.self, arguments: counter as any Counter) }
        await stopSkeinAndClose()
    }

    func testSendableRegistrationsResolveFromEverySurface() async throws {
        let application = try SkeinApplication {
            module {
                single(SendableCounter.self) { _ in SharedCounter() }
                factory((any SafeCounter).self) { _ in SharedCounter() }
                single((any Counter & Sendable)?.self, using: { SharedCounter() })
                single(Model.self) { _ in Model() }
                instance([Int].self, value: [1])
                scoped(Session.self, SharedCounter.self, using: SharedCounter.init)
            }
        }
        let scope = try application.createScope(Session.self, id: 1)
        _ = try application.get((any Counter).self)
        _ = try application.get(SendableCounter.self)
        _ = try await application.actorGet(SendableCounter.self)
        _ = try await application.actorGet((any SafeCounter).self)
        _ = try await application.actorGet(SendableCounter?.self)
        _ = try await application.actorGet(Model.self)
        _ = try await application.actorGet([Int].self)
        _ = try await scope.actorGet(SharedCounter.self)
        _ = try await scope.actorGet(SendableCounter.self)
        await application.close()
    }

    /// The compiler cannot see that `Service` is Sendable here, but only one type has this identity.
    func testConcreteTypeRegisteredByAGenericHelperStillResolves() async throws {
        func register<Service>(_ type: Service.Type, _ make: @escaping @MainActor () -> Service) -> Binding {
            single(type) { _ in make() }
        }
        let application = try SkeinApplication {
            module { register(Model.self) { Model() } }
        }
        _ = try await application.actorGet(Model.self)
        _ = try application.get(Model.self)
        await application.close()
    }

    func testValidationReportsACustomActorBindingThatNeedsANonSendableService() async throws {
        let application = try SkeinApplication {
            module {
                single((any Counter).self) { _ in PlainCounter() }
                actorSingle(NeedsCounter.self, isolatedTo: LifecycleTestActor.self, using: { @LifecycleTestActor (counter: any Counter & Sendable) in
                    NeedsCounter(counter: counter)
                }).root()
            }
        }
        await assertRefused { _ = try await application.actorGet(NeedsCounter.self) }
        XCTAssertThrowsError(try application.validateGraph()) { error in
            guard case .isolationMismatch = error as? GraphValidationError else {
                return XCTFail("Expected isolationMismatch, got \(error)")
            }
        }
        await application.close()
    }

    // MARK: Arguments

    func testArgumentsThatAreNotSendableAreRefusedByNonisolatedFactories() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedFactory(Result.self, arguments: SendableCounter.self, provider: { _, _ in Result() })
                nonisolatedFactory(Result.self, arguments: [Int].self, provider: { _, _ in Result() })
                nonisolatedFactory(Result.self, arguments: Int.self, provider: { _, _ in Result() })
            }
        }
        let plain: any Counter = PlainCounter()
        await assertRefused { _ = try application.get(Result.self, arguments: plain as any Counter) }

        let shared: SendableCounter = SharedCounter()
        _ = try application.get(Result.self, arguments: shared as SendableCounter)
        _ = try application.get(Result.self, arguments: [1])
        _ = try application.get(Result.self, arguments: 1)
        await application.close()
    }

    func testArgumentsThatAreNotSendableStillReachMainActorFactories() async throws {
        let application = try SkeinApplication {
            module { factory(Result.self, arguments: (any Counter).self, provider: { _, _ in Result() }) }
        }
        let plain: any Counter = PlainCounter()
        _ = try application.get(Result.self, arguments: plain as any Counter)
        await application.close()
    }

    private func assertRefused(
        file: StaticString = #filePath, line: UInt = #line,
        _ resolve: @MainActor () async throws -> Void
    ) async {
        do {
            try await resolve()
            XCTFail("Expected bindingIsolationMismatch", file: file, line: line)
        } catch {
            let underlying = (error as? SkeinResolutionError)?.underlying
            let cause = (underlying as? SkeinResolutionError)?.underlying ?? underlying
            guard case .bindingIsolationMismatch = cause as? SkeinError else {
                return XCTFail("Expected bindingIsolationMismatch, got \(error)", file: file, line: line)
            }
        }
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
extension SendableResolutionTests.Outer.Inner: Sendable where Value: Sendable {}
