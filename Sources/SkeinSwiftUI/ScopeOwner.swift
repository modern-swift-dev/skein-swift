#if canImport(SwiftUI)
    import Combine
    import Foundation
    import Skein

    /// Creates and owns the scope of a `.skeinScope(_:id:)` modifier for its view's SwiftUI identity.
    ///
    /// The scope is created lazily, on the first update that finds an application. A creation
    /// failure is kept, like a provider failure. When the owning view's identity ends, this object
    /// is deallocated and the scope begins closing.
    ///
    /// The class is not actor-isolated so SwiftUI can create it in `@StateObject` storage; its state
    /// is only read and written by ``entry(application:id:create:)``, which runs on the main actor.
    /// It conforms to `ObservableObject` only for that storage, whose initial value is evaluated once
    /// per view identity with every SDK. It never publishes.
    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *) final class ScopeOwner<Kind: SkeinScope>: ObservableObject {
        /// Never sends: the owner has no state that views observe.
        let objectWillChange = ObservableObjectPublisher()
        /// Distinguishes this owner's scope from other view-owned scopes with the same kind and ID.
        let token = UUID()
        private var scope: SkeinScopeInstance<Kind>?
        private var failure: SkeinError?
        #if DEBUG
            /// The inputs the scope was created from, and the latest ones seen since.
            private var originalInputs: Inputs?
            private var latestInputs: Inputs?

            private struct Inputs: Equatable {
                let application: OwnerIdentity?
                let id: AnyHashable
            }
        #endif

        /// Returns the scope's state, creating the scope when an application is available.
        ///
        /// - Parameters:
        ///   - application: The application in the owning view's environment, if any.
        ///   - id: The scope ID currently passed to the modifier.
        ///   - create: Creates the scope from an application and this owner's ``token``.
        /// - Returns: The environment entry describing the scope.
        @MainActor func entry(
            application: SkeinApplication?,
            id: AnyHashable,
            create: (SkeinApplication, UUID) throws(SkeinError) -> SkeinScopeInstance<Kind>
        ) -> SkeinScopeEnvironment.Entry {
            #if DEBUG
                diagnoseChangedInputs(Inputs(application: application?.container.owner, id: id))
            #endif
            if let scope {
                return .available(scope)
            }
            if let failure {
                return .failed(failure)
            }
            guard let application else {
                return .pending
            }
            #if DEBUG
                originalInputs = Inputs(application: application.container.owner, id: id)
                latestInputs = originalInputs
            #endif
            do throws(SkeinError) {
                let created = try create(application, token)
                scope = created
                return .available(created)
            } catch {
                failure = error
                return .failed(error)
            }
        }

        #if DEBUG
            /// Warns about an input that is ignored because the scope, or its failure, is kept.
            ///
            /// The owning view is evaluated for unrelated reasons too, so each change is reported once.
            @MainActor private func diagnoseChangedInputs(_ inputs: Inputs) {
                guard let original = originalInputs, inputs != latestInputs else {
                    return
                }
                latestInputs = inputs
                let kept = scope == nil ? "its original failure" : "its original scope"
                let modifier = "skeinScope(\(String(reflecting: Kind.self)), id:)"
                if inputs.application != original.application {
                    DeveloperWarning.handler(
                        """
                        \(modifier) kept \(kept) because the environment's Skein application changed. Scoped services \
                        still come from the previous application. Apply .id(...) with a value that changes together with \
                        the application.
                        """
                    )
                }
                if inputs.id != original.id {
                    DeveloperWarning.handler("\(modifier) kept \(kept) because its ID changed. Use .id(...) to replace it.")
                }
            }
        #endif

        deinit {
            // Erased so the closing task does not capture the generic scope kind.
            if let scope = scope as any ScopeStorage? {
                Task { await scope.close() }
            }
        }
    }
#endif
