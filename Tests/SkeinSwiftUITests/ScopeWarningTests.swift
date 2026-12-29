#if (canImport(AppKit) || (canImport(UIKit) && !os(watchOS))) && DEBUG
    import Skein
    @testable import SkeinSwiftUI
    import SwiftUI
    import XCTest

    /// `.skeinScope` keeps its first scope, and says so when an input it ignores changes.
    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
    @MainActor final class ScopeWarningTests: XCTestCase {
        private enum Account: SkeinScope {}

        private final class Model: ObservableObject {
            let owner: String
            init(owner: String) { self.owner = owner }
        }

        private final class Controls: ObservableObject {
            @Published var application: SkeinApplication?
            @Published var id = 1
            @Published var showsLateView = false
            @Published var tick = 0

            init(application: SkeinApplication) { self.application = application }
        }

        private struct Probe: View {
            @SkeinStateObject<Model> private var model: Model?
            let record: (String?) -> Void

            init(_ model: SkeinStateObject<Model>, record: @escaping (String?) -> Void) {
                _model = model
                self.record = record
            }

            var body: some View {
                record(model?.owner)
                return Text("probe")
            }
        }

        private struct Host: View {
            @ObservedObject var controls: Controls
            let record: (String, String?) -> Void

            var body: some View {
                VStack {
                    Text("\(controls.tick)")
                    if controls.showsLateView {
                        Probe(.resolving(in: Account.self)) { record("scoped", $0) }
                        Probe(.resolving()) { record("application", $0) }
                    }
                }
                .skeinScope(Account.self, id: controls.id)
                .environment(\.skeinApplication, controls.application)
            }
        }

        private var warnings: [String] = []

        override func setUp() async throws {
            DeveloperWarning.handler = { [weak self] in self?.warnings.append($0) }
        }

        override func tearDown() async throws {
            DeveloperWarning.handler = { debugPrint($0) }
        }

        private func application(for owner: String) throws -> SkeinApplication {
            try SkeinApplication {
                module {
                    factory(Model.self) { _ in Model(owner: owner) }
                    scoped(Account.self, Model.self) { _ in Model(owner: owner) }
                }
            }
        }

        func testReplacingTheApplicationWarnsAndKeepsTheScope() throws {
            let controls = try Controls(application: application(for: "Alice"))
            var seen: [String: String?] = [:]
            let host = TestViewHost(rootView: Host(controls: controls) { seen[$0] = $1 })
            defer { host.close() }
            host.layout()
            XCTAssertEqual(warnings, [])

            controls.application = try application(for: "Bob")
            settle(host)
            controls.showsLateView = true
            settle(host)
            XCTAssertEqual(seen, ["scoped": "Alice", "application": "Bob"])
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            XCTAssertTrue(warnings.first?.contains("application changed") ?? false, "\(warnings)")
            XCTAssertTrue(warnings.first?.contains(".id(...)") ?? false, "\(warnings)")

            // Nothing that matters changed again.
            controls.tick += 1
            settle(host)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
        }

        func testUnrelatedChangesDoNotWarn() throws {
            let controls = try Controls(application: application(for: "Alice"))
            let host = TestViewHost(rootView: Host(controls: controls) { _, _ in })
            defer { host.close() }
            host.layout()
            controls.tick += 1
            settle(host)
            controls.showsLateView = true
            settle(host)
            XCTAssertEqual(warnings, [])
        }

        func testChangingTheIDWarnsOnce() throws {
            let controls = try Controls(application: application(for: "Alice"))
            let host = TestViewHost(rootView: Host(controls: controls) { _, _ in })
            defer { host.close() }
            host.layout()
            controls.id = 2
            settle(host)
            controls.tick += 1
            settle(host)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            XCTAssertTrue(warnings.first?.contains("ID changed") ?? false, "\(warnings)")
        }

        func testChangingTheIDAfterCreationFailedWarns() async throws {
            let closed = try application(for: "Alice")
            await closed.close()
            let controls = Controls(application: closed)
            let host = TestViewHost(rootView: Host(controls: controls) { _, _ in })
            defer { host.close() }
            host.layout()
            controls.id = 2
            settle(host)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            XCTAssertTrue(warnings.first?.contains("failure") ?? false, "\(warnings)")
        }

        /// Lets SwiftUI deliver the published change before laying out.
        private func settle(_ host: TestViewHost<some View>) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.layout()
        }
    }
#endif
