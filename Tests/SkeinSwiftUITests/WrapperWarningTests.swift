#if (canImport(AppKit) || (canImport(UIKit) && !os(watchOS))) && DEBUG
    import Skein
    @testable import SkeinSwiftUI
    import SwiftUI
    import XCTest

    /// The errors and DEBUG warnings of the property wrappers point at the actual mistake.
    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *)
    @MainActor final class WrapperWarningTests: XCTestCase {
        private enum Account: SkeinScope {}
        private enum Kind: SkeinQualifier { case other }

        private final class Model: ObservableObject {
            let name: String
            init(_ name: String) { self.name = name }
        }

        /// Neither `Equatable` nor distinguishable by its description.
        private final class Session {}

        private final class Controls: ObservableObject {
            @Published var application: SkeinApplication?
            @Published var state: SkeinStateObject<Model>

            init(application: SkeinApplication?, state: SkeinStateObject<Model>) {
                self.application = application
                self.state = state
            }
        }

        private struct Probe: View {
            @SkeinStateObject<Model> private var model: Model?
            let record: (Result<Model, Error>?) -> Void

            init(_ model: SkeinStateObject<Model>, record: @escaping (Result<Model, Error>?) -> Void) {
                _model = model
                self.record = record
            }

            var body: some View {
                record($model)
                return Text("probe")
            }
        }

        private struct Host: View {
            @ObservedObject var controls: Controls
            let record: (Result<Model, Error>?) -> Void

            var body: some View {
                Probe(controls.state, record: record)
                    .environment(\.skeinApplication, controls.application)
            }
        }

        private var warnings: [String] = []
        private var results: [Result<Model, Error>?] = []

        override func setUp() async throws {
            DeveloperWarning.handler = { [weak self] in self?.warnings.append($0) }
        }

        override func tearDown() async throws {
            DeveloperWarning.handler = { debugPrint($0) }
        }

        private func makeApplication() throws -> SkeinApplication {
            try SkeinApplication {
                module {
                    factory(Model.self) { _ in Model("plain") }
                    factory(Model.self, qualifier: Kind.other) { _ in Model("other") }
                    factory(Model.self, arguments: Session.self) { _, _ in Model("session") }
                    factory(Model.self, arguments: Session?.self) { _, _ in Model("optional session") }
                    factory(Model.self, arguments: Int.self) { _, _ in Model("number") }
                    scoped(Account.self, Model.self) { _ in Model("scoped") }
                }
            }
        }

        // MARK: Misplaced modifiers

        func testScopeOutsideItsApplicationSaysHowToOrderTheModifiers() throws {
            let host = try TestViewHost(
                rootView: Probe(.resolving(in: Account.self)) { [weak self] in self?.results.append($0) }
                    .skeinApplication(makeApplication())
                    .skeinScope(Account.self, id: 1)
            )
            defer { host.close() }
            host.layout()
            guard case let .failure(error)?? = results.last else {
                return XCTFail("Expected a failure, got \(results)")
            }
            XCTAssertEqual(error as? SkeinSwiftUIError, .missingApplication)
            XCTAssertTrue(error.localizedDescription.contains("outside any .skeinScope"), error.localizedDescription)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            XCTAssertTrue(warnings.first?.contains("Apply .skeinApplication(_:) outside .skeinScope") ?? false, "\(warnings)")
        }

        func testMissingApplicationAloneDoesNotMentionAMisplacedModifier() {
            let host = TestViewHost(rootView: Probe(.resolving(in: Account.self)) { _ in }.skeinScope(Account.self, id: 1))
            defer { host.close() }
            host.layout()
            XCTAssertEqual(warnings, [])
        }

        // MARK: Explicit instances

        func testInstanceReplacesARetryableFailureOnly() throws {
            let controls = Controls(application: nil, state: .resolving())
            let host = makeHost(controls)
            defer { host.close() }
            XCTAssertThrowsError(try XCTUnwrap(results.last ?? nil).get()) {
                XCTAssertEqual($0 as? SkeinSwiftUIError, .missingApplication)
            }
            let adopted = Model("adopted")
            change(host) { controls.state = .instance(adopted) }
            XCTAssertTrue(try XCTUnwrap(results.last ?? nil).get() === adopted)
            XCTAssertEqual(warnings, [])

            change(host) { controls.state = .instance(Model("ignored")) }
            XCTAssertTrue(try XCTUnwrap(results.last ?? nil).get() === adopted)
            assertOneWarning(naming: "instance")
        }

        // MARK: Changed inputs

        func testWarningNamesTheApplication() throws {
            try assertWarning(naming: "application", from: .resolving()) { $0.application = try self.makeApplication() }
        }

        func testWarningNamesTheQualifier() throws {
            try assertWarning(naming: "qualifier", from: .resolving()) { $0.state = .resolving(qualifier: Kind.other) }
        }

        func testWarningNamesTheArguments() throws {
            try assertWarning(naming: "arguments", from: .resolving(arguments: 1)) { $0.state = .resolving(arguments: 2) }
        }

        func testWarningNamesTheInstance() throws {
            try assertWarning(naming: "instance", from: .resolving()) { $0.state = .instance(Model("late")) }
        }

        func testWarningNamesTheScopeKind() throws {
            try assertWarning(naming: "scope kind", from: .resolving()) { $0.state = .resolving(in: Account.self) }
        }

        func testDifferentInstancesOfAClassAreDifferentArguments() throws {
            let first = Session()
            let controls = try Controls(application: makeApplication(), state: .resolving(arguments: first))
            let host = makeHost(controls)
            defer { host.close() }
            change(host) { controls.state = .resolving(arguments: first) }
            XCTAssertEqual(warnings, [])
            change(host) { controls.state = .resolving(arguments: Session()) }
            assertOneWarning(naming: "arguments")
        }

        func testDifferentInstancesInAnOptionalAreDifferentArguments() throws {
            let first: Session? = Session()
            let second: Session? = Session()
            let controls = try Controls(application: makeApplication(), state: .resolving(arguments: first))
            let host = makeHost(controls)
            defer { host.close() }
            change(host) { controls.state = .resolving(arguments: first) }
            XCTAssertEqual(warnings, [])
            change(host) { controls.state = .resolving(arguments: second) }
            assertOneWarning(naming: "arguments")
        }

        func testScopedWrapperIgnoresAnApplicationItDoesNotUse() throws {
            let controls = try Controls(application: makeApplication(), state: .resolving(in: Account.self))
            let host = try TestViewHost(
                rootView: Host(controls: controls) { [weak self] in self?.results.append($0) }
                    .skeinScope(Account.self, id: 1)
                    .skeinApplication(makeApplication())
            )
            defer { host.close() }
            host.layout()
            XCTAssertEqual(try XCTUnwrap(results.last ?? nil).get().name, "scoped")
            let application = try makeApplication()
            change(host) { controls.application = application }
            XCTAssertEqual(warnings, [])
        }

        // MARK: Helpers

        private func assertWarning(
            naming input: String, from state: SkeinStateObject<Model>, line: UInt = #line, _ apply: (Controls) throws -> Void
        ) throws {
            let controls = try Controls(application: makeApplication(), state: state)
            let host = makeHost(controls)
            defer { host.close() }
            let original = try XCTUnwrap(results.last ?? nil, line: line).get()
            try apply(controls)
            settle(host)
            XCTAssertTrue(try XCTUnwrap(results.last ?? nil, line: line).get() === original, line: line)
            assertOneWarning(naming: input, line: line)
        }

        private func assertOneWarning(naming input: String, line: UInt = #line) {
            XCTAssertEqual(warnings.count, 1, "\(warnings)", line: line)
            XCTAssertTrue(warnings.first?.contains("because its \(input) changed") ?? false, "\(warnings)", line: line)
        }

        private func makeHost(_ controls: Controls) -> TestViewHost<Host> {
            let host = TestViewHost(rootView: Host(controls: controls) { [weak self] in self?.results.append($0) })
            host.layout()
            return host
        }

        private func change(_ host: TestViewHost<some View>, _ apply: () -> Void) {
            apply()
            settle(host)
        }

        /// Lets SwiftUI deliver the published change before laying out.
        private func settle(_ host: TestViewHost<some View>) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.layout()
        }
    }
#endif
