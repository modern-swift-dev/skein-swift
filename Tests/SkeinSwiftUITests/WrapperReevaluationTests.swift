#if canImport(AppKit) || (canImport(UIKit) && !os(watchOS))
    import Combine
    import Observation
    import Skein
    import SkeinSwiftUI
    import SwiftUI
    import XCTest

    /// Pins that a view using a Skein property wrapper keeps SwiftUI's "inputs unchanged" short
    /// circuit: an unrelated parent update must not re-evaluate the view's body.
    final class WrapperReevaluationTests: XCTestCase {
        enum SessionScope: SkeinScope {}

        @Observable @MainActor final class ObservedModel {}

        @MainActor final class LegacyModel: ObservableObject {}

        @MainActor final class BodyCounter {
            var value = 0
        }

        @MainActor final class Controls: ObservableObject {
            @Published var tick = 0
        }

        enum Probe {
            case state
            case stateInScope
            case stateObject
            case stateObjectInstance(LegacyModel)
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        struct StateProbe: View {
            @SkeinState<ObservedModel> private var model: ObservedModel?
            let counter: BodyCounter

            init(counter: BodyCounter, state: SkeinState<ObservedModel>) {
                self.counter = counter
                _model = state
            }

            var body: some View {
                counter.value += 1
                return Text(model == nil ? "missing" : "resolved")
            }
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        struct StateObjectProbe: View {
            @SkeinStateObject<LegacyModel> private var model: LegacyModel?
            let counter: BodyCounter

            init(counter: BodyCounter, state: SkeinStateObject<LegacyModel>) {
                self.counter = counter
                _model = state
            }

            var body: some View {
                counter.value += 1
                return Text(model == nil ? "missing" : "resolved")
            }
        }

        @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
        struct Parent: View {
            @ObservedObject var controls: Controls
            let probe: Probe
            let counter: BodyCounter

            var body: some View {
                VStack {
                    Text("\(controls.tick)")
                    switch probe {
                        case .state:
                            StateProbe(counter: counter, state: .resolving())
                        case .stateInScope:
                            StateProbe(counter: counter, state: .resolving(in: SessionScope.self))
                                .skeinScope(SessionScope.self, id: 1)
                        case .stateObject:
                            StateObjectProbe(counter: counter, state: .resolving())
                        case let .stateObjectInstance(model):
                            StateObjectProbe(counter: counter, state: .instance(model))
                    }
                }
            }
        }

        @MainActor func testSkeinStateViewIsNotReevaluatedWhenItsParentUpdates() throws {
            try assertNoReevaluation(for: .state)
        }

        @MainActor func testSkeinStateViewInAViewOwnedScopeIsNotReevaluatedWhenItsParentUpdates() throws {
            try assertNoReevaluation(for: .stateInScope)
        }

        @MainActor func testSkeinStateObjectViewIsNotReevaluatedWhenItsParentUpdates() throws {
            try assertNoReevaluation(for: .stateObject)
        }

        @MainActor func testSkeinStateObjectInstanceViewIsNotReevaluatedWhenItsParentUpdates() throws {
            try assertNoReevaluation(for: .stateObjectInstance(LegacyModel()))
        }

        @MainActor private func assertNoReevaluation(for probe: Probe, file: StaticString = #filePath, line: UInt = #line) throws {
            guard #available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *) else {
                throw XCTSkip("SkeinSwiftUI requires iOS 17, tvOS 17, macOS 15, watchOS 10, or visionOS 1.")
            }
            let application = try SkeinApplication {
                module {
                    single(ObservedModel.self) { _ in ObservedModel() }
                    single(LegacyModel.self) { _ in LegacyModel() }
                    scoped(SessionScope.self, ObservedModel.self) { _ in ObservedModel() }
                }
            }
            let controls = Controls()
            let counter = BodyCounter()
            let host = TestViewHost(rootView: Parent(controls: controls, probe: probe, counter: counter).skeinApplication(application))
            defer { host.close() }
            host.layout()
            // A freshly shown hosting window may re-render its whole tree on every update until
            // UIKit finishes activating it, which takes longer on a busy machine. Wait for an update
            // that leaves the probe alone so only wrapper-caused evaluations count.
            var initialEvaluations: Int
            let deadline = Date().addingTimeInterval(10)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                host.layout()
                initialEvaluations = counter.value
                controls.tick += 1
                host.layout()
            } while counter.value != initialEvaluations && Date() < deadline
            initialEvaluations = counter.value
            XCTAssertGreaterThan(initialEvaluations, 0, "The probe view was never rendered", file: file, line: line)

            for _ in 0 ..< 3 {
                controls.tick += 1
                host.layout()
            }

            XCTAssertEqual(counter.value, initialEvaluations, "Parent updates re-evaluated the probe view's body", file: file, line: line)
        }
    }
#endif
