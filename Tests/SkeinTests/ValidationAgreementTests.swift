import Skein
import XCTest

/// Validation reports the fault that resolving the same root meets.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
@MainActor final class ValidationAgreementTests: XCTestCase {
    private protocol Node: Sendable { init() }
    private struct A: Node {}
    private struct B: Node {}
    private struct C: Node {}
    private struct D: Node {}

    private enum First: SkeinScope {}
    private enum Second: SkeinScope {}

    // MARK: Known graphs

    func testLoopBetweenASingleAndAScopedBinding() async throws {
        try await assertFault(.missing, a: .init(.single, .nonisolated), b: .init(.firstScope, .nonisolated)) {
            guard case let .rootDependsOnScopedBinding(path, _) = $0 else {
                return false
            }
            return path.suffix(2) == [String(reflecting: A.self), String(reflecting: B.self)]
        }
    }

    func testLoopBetweenTwoScopeKinds() async throws {
        // Entering from either side, the first dependency already crosses scopes.
        try await assertFault(.missing, a: .init(.firstScope, .nonisolated), b: .init(.secondScope, .nonisolated)) {
            guard case .crossScopeDependency = $0 else {
                return false
            }
            return true
        }
    }

    func testLoopBetweenAMainActorAndANonisolatedBinding() async throws {
        try await assertFault(.isolation, a: .init(.single, .nonisolated), b: .init(.single, .mainActor)) {
            guard case let .isolationMismatch(path, parent, dependency) = $0 else {
                return false
            }
            return path.suffix(2) == [String(reflecting: A.self), String(reflecting: B.self)]
                && parent == .nonisolated && dependency == .mainActor
        }
    }

    func testGenuineLoop() async throws {
        let names = [String(reflecting: A.self), String(reflecting: B.self)]
        try await assertFault(.cycle, a: .init(.single, .nonisolated), b: .init(.factory, .nonisolated)) {
            $0 == .circularDependency(path: names + names.prefix(1)) || $0 == .circularDependency(path: names.reversed() + names.suffix(1))
        }
    }

    /// Checks two bindings that depend on each other, declaring each of them as the root in turn.
    private func assertFault(
        _ fault: Fault, a: Shape, b: Shape, line: UInt = #line, matches: (GraphValidationError) -> Bool
    ) async throws {
        for rootIsA in [true, false] {
            let first = makeBinding(A.self, a, B.self)
            let second = makeBinding(B.self, b, A.self)
            let application = try SkeinApplication {
                Module { rootIsA ? first.root() : first; rootIsA ? second : second.root() }
            }
            XCTAssertThrowsError(try application.validateGraph(), line: line) {
                XCTAssertTrue(($0 as? GraphValidationError).map(matches) ?? false, "\($0)", line: line)
            }
            let resolved = rootIsA
                ? await resolve(A.self, a.lifetime, in: application) : await resolve(B.self, b.lifetime, in: application)
            XCTAssertEqual(resolved, fault, line: line)
            await application.close()
        }
    }

    // MARK: Random graphs

    func testRandomGraphs() async throws {
        var generator = SplitMix64(state: 42)
        let types: [any Node.Type] = [A.self, B.self, C.self, D.self]
        let allIsolations = Isolation.allCases
        var faults: [Fault: Int] = [:]
        for graph in 0 ..< 400 {
            let specs = types.indices.flatMap { type in
                [Bool.random(using: &generator) ? Lifetime.single : .factory, .firstScope, .secondScope].compactMap { lifetime -> Spec? in
                    guard Int.random(in: 0 ..< 3, using: &generator) > 0 else {
                        return nil
                    }
                    let isolation = graph.isMultiple(of: 2) ? Isolation.nonisolated : allIsolations[Int.random(in: allIsolations.indices, using: &generator)]
                    let dependencies = (0 ..< Int.random(in: 0 ... 2, using: &generator)).map { _ in
                        Int.random(in: types.indices, using: &generator)
                    }
                    return Spec(type: type, shape: .init(lifetime, isolation), dependencies: dependencies)
                }
            }
            for root in specs.indices {
                let bindings = specs.indices.map { index in
                    let binding = makeBinding(specs[index], types)
                    return index == root ? binding.root() : binding
                }
                let application = try SkeinApplication { Module { for binding in bindings { binding } } }
                let resolved = await resolve(types[specs[root].type], specs[root].shape.lifetime, in: application)
                XCTAssertEqual(validate(application), resolved, "graph \(graph), root \(specs[root]), bindings \(specs)")
                faults[resolved, default: 0] += 1
                await application.close()
            }
        }
        // The graphs are only worth comparing when they cover every outcome.
        for fault in Fault.allCases where fault != .unexpected {
            XCTAssertGreaterThan(faults[fault, default: 0], 50, "\(fault)")
        }
        XCTAssertNil(faults[.unexpected])
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    // MARK: Building and classifying

    private enum Lifetime { case single, factory, firstScope, secondScope }
    private enum Isolation: CaseIterable { case mainActor, nonisolated, customActor }

    private struct Shape {
        let lifetime: Lifetime
        let isolation: Isolation
        init(_ lifetime: Lifetime, _ isolation: Isolation) {
            self.lifetime = lifetime
            self.isolation = isolation
        }
    }

    private struct Spec {
        let type: Int
        let shape: Shape
        let dependencies: [Int]
    }

    /// What went wrong, in terms that validation and resolution share.
    private enum Fault: CaseIterable { case none, missing, cycle, isolation, unexpected }

    private func validate(_ application: SkeinApplication) -> Fault {
        do {
            _ = try application.validateGraph()
            return .none
        } catch {
            return switch error as? GraphValidationError {
                case .missingBinding,
                     .rootDependsOnScopedBinding,
                     .crossScopeDependency: .missing
                case .circularDependency: .cycle
                case .isolationMismatch: .isolation
                case nil: .unexpected
            }
        }
    }

    private func resolve(_ type: (some Node).Type, _ lifetime: Lifetime, in application: SkeinApplication) async -> Fault {
        do {
            switch lifetime {
                case .single,
                     .factory: _ = try await application.actorGet(type)
                case .firstScope: _ = try await application.createScope(First.self, id: 1).actorGet(type)
                case .secondScope: _ = try await application.createScope(Second.self, id: 1).actorGet(type)
            }
            return .none
        } catch {
            return switch (error as? SkeinResolutionError)?.underlying as? SkeinError {
                case .missingBinding: .missing
                case .circularDependency: .cycle
                case .bindingIsolationMismatch: .isolation
                default: .unexpected
            }
        }
    }

    private func makeBinding(_ spec: Spec, _ types: [any Node.Type]) -> Skein.Binding {
        func one(_ type: (some Node).Type, _ first: (some Node).Type) -> Skein.Binding { makeBinding(type, spec.shape, first) }
        func two(_ type: (some Node).Type, _ first: (some Node).Type, _ second: (some Node).Type) -> Skein.Binding {
            makeBinding(type, spec.shape, first, second)
        }
        let dependencies = spec.dependencies.map { types[$0] }
        return switch dependencies.count {
            case 0: makeBinding(types[spec.type], spec.shape)
            case 1: one(types[spec.type], dependencies[0])
            default: two(types[spec.type], dependencies[0], dependencies[1])
        }
    }

    private func makeBinding<Service: Node, each Dependency: Node>(
        _ type: Service.Type, _ shape: Shape, _: repeat (each Dependency).Type
    ) -> Skein.Binding {
        let main: @MainActor (repeat each Dependency) throws -> Service = { (_: repeat each Dependency) in Service() }
        let concurrent: @Sendable (repeat each Dependency) throws -> Service = { (_: repeat each Dependency) in Service() }
        let actor: @LifecycleTestActor @Sendable (repeat each Dependency) async throws -> Service = { (_: repeat each Dependency) in Service() }
        return switch (shape.lifetime, shape.isolation) {
            case (.single, .mainActor): single(type, using: main)
            case (.single, .nonisolated): nonisolatedSingle(type, using: concurrent)
            case (.single, .customActor): actorSingle(type, isolatedTo: LifecycleTestActor.self, using: actor)
            case (.factory, .mainActor): factory(type, using: main)
            case (.factory, .nonisolated): nonisolatedFactory(type, using: concurrent)
            case (.factory, .customActor): actorFactory(type, isolatedTo: LifecycleTestActor.self, using: actor)
            case (.firstScope, .mainActor): scoped(type, scope: First.self, using: main)
            case (.firstScope, .nonisolated): nonisolatedScoped(type, scope: First.self, using: concurrent)
            case (.firstScope, .customActor): actorScoped(type, scope: First.self, isolatedTo: LifecycleTestActor.self, using: actor)
            case (.secondScope, .mainActor): scoped(type, scope: Second.self, using: main)
            case (.secondScope, .nonisolated): nonisolatedScoped(type, scope: Second.self, using: concurrent)
            case (.secondScope, .customActor): actorScoped(type, scope: Second.self, isolatedTo: LifecycleTestActor.self, using: actor)
        }
    }
}
