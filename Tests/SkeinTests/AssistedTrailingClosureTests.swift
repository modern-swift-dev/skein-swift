import Skein
import XCTest

/// An unlabelled trailing closure on an assisted factory is the provider, not a constructor.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
@MainActor final class AssistedTrailingClosureTests: XCTestCase {
    /// `Sendable` and not `Sendable`, because each kind has its own overloads.
    private struct Page: Sendable { let title: String }
    private final class Screen {
        let title: String
        init(title: String) { self.title = title }
    }

    private struct Store: Sendable { let name = "store" }

    private struct Labelled: Sendable {
        struct Negative: Error {}
        let title: String
        init(number: Int, store: Store) throws {
            guard number >= 0 else {
                throw Negative()
            }
            title = "\(store.name) \(number)"
        }
    }

    func testClosureThatIgnoresTheResolver() async throws {
        let application = try SkeinApplication {
            module {
                factory(Page.self, arguments: Int.self) { _, id in Page(title: "Page \(id)") }
                factory(Screen.self, arguments: Int.self) { _, id in Screen(title: "Screen \(id)") }
                nonisolatedFactory(Page.self, arguments: String.self) { _, id in Page(title: "Page \(id)") }
                actorFactory(Page.self, arguments: Bool.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor _, id in
                    Page(title: "Page \(id)")
                }
            }
        }
        XCTAssertEqual(try application.get(Page.self, arguments: 3).title, "Page 3")
        XCTAssertEqual(try application.get(Screen.self, arguments: 3).title, "Screen 3")
        XCTAssertEqual(try application.nonisolatedGet(Page.self, arguments: "three").title, "Page three")
        let page = try await application.actorGet(Page.self, arguments: true)
        XCTAssertEqual(page.title, "Page true")
        await application.close()
    }

    func testClosureThatUsesTheResolver() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Store.self) { _ in Store() }
                factory(Page.self, arguments: Int.self) { resolver, id in
                    let store = try resolver.get(Store.self)
                    return Page(title: "\(store.name) \(id)")
                }
                factory(Screen.self, arguments: Int.self) { try Screen(title: "\($0.get(Store.self).name) \($1)") }
                nonisolatedFactory(Page.self, arguments: String.self) { resolver, id in
                    let store = try resolver.nonisolatedGet(Store.self)
                    return Page(title: "\(store.name) \(id)")
                }
                actorFactory(Page.self, arguments: Bool.self, isolatedTo: LifecycleTestActor.self) { @LifecycleTestActor resolver, id in
                    let store = try await resolver.actorGet(Store.self)
                    return Page(title: "\(store.name) \(id)")
                }
            }
        }
        XCTAssertEqual(try application.get(Page.self, arguments: 3).title, "store 3")
        XCTAssertEqual(try application.get(Screen.self, arguments: 3).title, "store 3")
        XCTAssertEqual(try application.nonisolatedGet(Page.self, arguments: "three").title, "store three")
        let page = try await application.actorGet(Page.self, arguments: true)
        XCTAssertEqual(page.title, "store true")
        await application.close()
    }

    /// A closure whose types only fit a constructor is still accepted as one.
    func testClosureWithDeclaredDependencies() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Store.self) { _ in Store() }
                factory(Page.self, arguments: Int.self) { (id: Int, store: Store) in Page(title: "\(store.name) \(id)") }
                nonisolatedFactory(Page.self, arguments: String.self) { (id: String, store: Store) in Page(title: "\(store.name) \(id)") }
            }
        }
        XCTAssertEqual(try application.get(Page.self, arguments: 3).title, "store 3")
        XCTAssertEqual(try application.nonisolatedGet(Page.self, arguments: "three").title, "store three")
        await application.close()
    }

    func testLabelledAndThrowingInitialisers() async throws {
        let application = try SkeinApplication {
            module {
                nonisolatedSingle(Store.self) { _ in Store() }
                factory(Screen.self, arguments: String.self, using: Screen.init(title:))
                factory(Labelled.self, arguments: Int.self, using: Labelled.init)
                nonisolatedFactory(Labelled.self, arguments: Int8.self, using: { try Labelled(number: Int($0), store: $1) })
                actorFactory(
                    Labelled.self, arguments: Int16.self, isolatedTo: LifecycleTestActor.self,
                    using: { @LifecycleTestActor (number: Int16, store: Store) in try Labelled(number: Int(number), store: store) }
                )
            }
        }
        XCTAssertEqual(try application.get(Screen.self, arguments: "title").title, "title")
        XCTAssertEqual(try application.get(Labelled.self, arguments: 3).title, "store 3")
        XCTAssertThrowsError(try application.get(Labelled.self, arguments: -1)) {
            XCTAssertTrue(($0 as? SkeinResolutionError)?.underlying is Labelled.Negative, "\($0)")
        }
        XCTAssertEqual(try application.nonisolatedGet(Labelled.self, arguments: Int8(3)).title, "store 3")
        let labelled = try await application.actorGet(Labelled.self, arguments: Int16(3))
        XCTAssertEqual(labelled.title, "store 3")
        await application.close()
    }
}
