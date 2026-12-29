#if canImport(AppKit) || (canImport(UIKit) && !os(watchOS))
    import Skein
    @testable import SkeinSwiftUI
    import SwiftUI
    import XCTest

    @available(iOS 17, tvOS 17, macOS 15, visionOS 1, *)
    @MainActor final class ScopeOwnerIdentityTests: XCTestCase {
        private enum Session: SkeinScope {}
        @MainActor private final class Model: ObservableObject {}

        private struct Screen: View {
            @SkeinStateObject<Model> private var model: Model?

            init() {
                _model = .resolving(in: Session.self)
            }

            var body: some View {
                Text(model == nil ? "missing" : "resolved")
            }
        }

        /// Counts disposals and keeps the task started by the latest one.
        @MainActor private final class Probe {
            var disposals = 0
            var next: Task<Void, Never>?
        }

        func testViewReleasedFromATaskStartedByAnEarlierDisposerClosesItsScope() async throws {
            let probe = Probe()
            let rounds = 50
            for _ in 0 ..< rounds {
                let gate = expectation(description: "view-owned scope disposed")
                let application = try Self.application(probe) {
                    probe.next = Task { @MainActor in
                        // Runs after the scope that started it has been freed.
                        try? await Task.sleep(for: .milliseconds(1))
                        guard let application = try? Self.application(probe, onClose: { gate.fulfill() }) else {
                            return
                        }
                        Self.showAndRelease(application)
                    }
                }
                Self.showAndRelease(application)
                await fulfillment(of: [gate], timeout: 2)
            }
            XCTAssertEqual(probe.disposals, rounds * 2)
        }

        private static func application(
            _ probe: Probe,
            onClose: @escaping @MainActor () -> Void
        ) throws -> SkeinApplication {
            try SkeinApplication {
                module {
                    scoped(Session.self, Model.self, onClose: { _ in
                        probe.disposals += 1
                        onClose()
                    }, provider: { _ in Model() })
                }
            }
        }

        private static func showAndRelease(_ application: SkeinApplication) {
            let host = TestViewHost(rootView: Screen().skeinScope(Session.self, id: 1).skeinApplication(application))
            host.layout()
            host.close()
        }
    }
#endif
