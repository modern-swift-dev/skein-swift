import Skein
import XCTest

/// Overriding a declared root keeps it a root, and duplicate mistakes are blamed on the right binding.
@MainActor final class OverridingRootTests: XCTestCase {
    private struct Missing: Sendable {}
    private struct Root: Sendable {
        init() {}
        init(_: Missing) {}
    }

    private struct Other: Sendable {}

    func testOverrideInheritsAStructuralRoot() throws {
        let base = module { factory(Root.self) { _ in Root() }.root() }
        let overlay = module { factory(Root.self, using: Root.init(_:)) }
        let application = try SkeinApplication { base.overriding(overlay) }
        XCTAssertThrowsError(try application.validateGraph()) {
            guard case let .missingBinding(type, _, _)? = $0 as? GraphValidationError else {
                return XCTFail("\($0)")
            }
            XCTAssertEqual(type, String(reflecting: Missing.self))
        }
    }

    func testOverrideInheritsAnEagerRoot() async throws {
        let created = LockedCounter()
        let base = module { single(Root.self) { _ in Root() }.root(.eager) }
        let first = module { single(Root.self) { _ in Root() } }
        let second = module {
            single(Root.self) { _ in
                created.increment()
                return Root()
            }
        }
        // Also through more than one overlay.
        let application = try await SkeinApplication(validation: .declaredRoots) {
            base.overriding(first).overriding(second)
        }
        XCTAssertEqual(created.value, 1)
        await application.close()
    }

    func testOverrideKeepsItsOwnPolicy() async throws {
        let created = LockedCounter()
        let base = module { single(Root.self) { _ in Root() }.root(.eager) }
        let overlay = module {
            single(Root.self) { _ in
                created.increment()
                return Root()
            }.root(.structural)
        }
        let application = try await SkeinApplication(validation: .declaredRoots) { base.overriding(overlay) }
        XCTAssertEqual(created.value, 0)
        await application.close()
    }

    func testInheritedPolicyThatIsInvalidFails() {
        let base = module { factory(Root.self, arguments: Int.self) { _, _ in Root() }.root(.eager) }
        let overlay = module { factory(Root.self, arguments: Int.self) { _, _ in Root() } }
        XCTAssertThrowsError(try SkeinApplication { base.overriding(overlay) }) {
            XCTAssertEqual($0 as? SkeinError, .eagerAssistedRoot(type: String(reflecting: Root.self), qualifier: nil))
        }
    }

    func testDuplicateInTheOverlayIsReportedInsteadOfAValidOverride() {
        let base = module { factory(Root.self) { _ in Root() } }
        let overlay = module {
            factory(Root.self) { _ in Root() }
            factory(Other.self, fileID: "overlay", line: 1) { _ in Other() }
            factory(Other.self, fileID: "overlay", line: 2) { _ in Other() }
        }
        assertDuplicateOther(in: base.overriding(overlay), file: "overlay")
    }

    func testDuplicateInTheOverlayOfAnOverriddenBindingNamesBothOverlayRegistrations() {
        let base = module { factory(Other.self) { _ in Other() } }
        let overlay = module {
            factory(Other.self, fileID: "overlay", line: 1) { _ in Other() }
            factory(Other.self, fileID: "overlay", line: 2) { _ in Other() }
        }
        assertDuplicateOther(in: base.overriding(overlay), file: "overlay")
    }

    func testDuplicateInTheBaseIsReportedEvenWhenItIsOverridden() {
        let base = module {
            factory(Root.self) { _ in Root() }
            factory(Other.self, fileID: "base", line: 1) { _ in Other() }
            factory(Other.self, fileID: "base", line: 2) { _ in Other() }
        }
        let overlay = module {
            factory(Root.self) { _ in Root() }
            factory(Other.self) { _ in Other() }
        }
        assertDuplicateOther(in: base.overriding(overlay), file: "base")
    }

    private func assertDuplicateOther(in module: Module, file fileID: String, line: UInt = #line) {
        XCTAssertThrowsError(try SkeinApplication { module }, line: line) {
            guard let error = $0 as? SkeinConfigurationError else {
                return XCTFail("\($0)", line: line)
            }
            XCTAssertEqual(error.underlying, .duplicateBinding(type: String(reflecting: Other.self), qualifier: nil), line: line)
            XCTAssertEqual(error.firstRegistration, SkeinSourceLocation(fileID: fileID, line: 1), line: line)
            XCTAssertEqual(error.duplicateRegistration, SkeinSourceLocation(fileID: fileID, line: 2), line: line)
        }
    }
}
