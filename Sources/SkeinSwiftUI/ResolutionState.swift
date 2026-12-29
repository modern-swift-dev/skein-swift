#if canImport(SwiftUI)
    import Combine
    import Skein

    /// The retained resolution result of a SwiftUI property wrapper, shared by
    /// ``SkeinStateObject`` and ``SkeinState``.
    ///
    /// The first result is kept for the wrapper's SwiftUI identity. The exceptions are the
    /// "not there yet" failures, ``SkeinSwiftUIError/missingApplication`` and
    /// ``SkeinSwiftUIError/missingScope(scope:)``, which are retried on every update until the
    /// application or scope appears. Successful results, provider failures and
    /// ``SkeinSwiftUIError/scopeCreationFailed(scope:underlying:)`` are never retried.
    ///
    /// It conforms to `ObservableObject` only so that ``SkeinState`` can keep it in `@StateObject`,
    /// whose initial value is evaluated once per view identity with every SDK. It never publishes.
    @MainActor
    @available(iOS 17, tvOS 17, macOS 15, watchOS 10, visionOS 1, *) final class ResolutionState<Model>: @preconcurrency ObservableObject {
        /// Never sends: changes to the model are observed by the wrapper, not through this state.
        let objectWillChange = ObservableObjectPublisher()
        /// The retained result, or `nil` before the first update.
        private(set) var result: Result<Model, Error>?
        private let wrapperName: String
        #if DEBUG
            /// The inputs the result came from, and the latest ones seen since.
            private var originalInputs: Inputs?
            private var latestInputs: Inputs?
            private var hasReportedMisplacedScope = false

            private struct Inputs: Equatable {
                /// `nil` also for a wrapper that does not resolve from the application.
                let application: OwnerIdentity?
                let configuration: ResolutionConfiguration
            }
        #endif

        /// The retained model, or `nil` before resolution or after a failure.
        var model: Model? {
            guard case let .success(model)? = result else {
                return nil
            }
            return model
        }

        /// Creates the state for a wrapper.
        ///
        /// The state does not take the wrapper's request here. A wrapper creates its state as the
        /// initial value of `@State` or `@StateObject`, and an initial value that captures the generic
        /// request makes SwiftUI treat the wrapper as changed on every parent update, re-evaluating
        /// the view's body. The request is adopted on the first ``resolveIfNeeded(environment:request:)``
        /// instead, which SwiftUI calls before the body.
        ///
        /// - Parameter wrapperName: The wrapper's type name, used in DEBUG diagnostics.
        init(wrapperName: String) {
            self.wrapperName = wrapperName
        }

        /// Resolves the model when no result is retained yet, or when the retained result is a
        /// retryable "not there yet" failure.
        ///
        /// A request that already has its model, such as an `instance` request, supplies it instead.
        ///
        /// - Parameters:
        ///   - environment: What the wrapper finds in its SwiftUI environment.
        ///   - request: The wrapper's current request.
        /// - Returns: The model that became available during this call, or `nil` when nothing new is available.
        @discardableResult
        func resolveIfNeeded(environment: WrapperEnvironment, request: ResolutionRequest<Model>) -> Model? {
            #if DEBUG
                let inputs = Inputs(
                    application: request.configuration.usesApplication ? environment.application?.container.owner : nil,
                    configuration: request.configuration
                )
            #endif
            if let result, !isRetryable(result) {
                #if DEBUG
                    diagnoseChangedInputs(inputs)
                #endif
                return nil
            }
            #if DEBUG
                originalInputs = inputs
                latestInputs = inputs
            #endif
            result = request.initialResult ?? Result { try request.resolve(environment) }
            #if DEBUG
                diagnoseMisplacedScope(environment: environment)
            #endif
            return model
        }

        private func isRetryable(_ result: Result<Model, Error>) -> Bool {
            guard case let .failure(error) = result else {
                return false
            }
            switch error as? SkeinSwiftUIError {
                case .missingApplication,
                     .missingScope: return true
                case .scopeCreationFailed,
                     nil: return false
            }
        }

        #if DEBUG
            /// Warns about an input that is ignored because the result is kept.
            ///
            /// Wrappers are updated for unrelated reasons too, so each change is reported once.
            private func diagnoseChangedInputs(_ inputs: Inputs) {
                guard let original = originalInputs, inputs != latestInputs else {
                    return
                }
                latestInputs = inputs
                var changes = original.configuration.changes(to: inputs.configuration)
                if changes.isEmpty, inputs.application != original.application {
                    changes = ["application"]
                }
                guard !changes.isEmpty else {
                    return
                }
                DeveloperWarning.handler(
                    "\(wrapperName) kept its original result because its \(changes.joined(separator: " and ")) changed. Use .id(...) to replace it."
                )
            }

            /// Warns when the wrapper finds an application that the scope above it did not find.
            private func diagnoseMisplacedScope(environment: WrapperEnvironment) {
                guard case let .failure(error)? = result, error as? SkeinSwiftUIError == .missingApplication,
                      environment.application != nil, !hasReportedMisplacedScope else {
                    return
                }
                hasReportedMisplacedScope = true
                DeveloperWarning.handler(
                    "\(wrapperName) found an application, but the .skeinScope above it did not. Apply .skeinApplication(_:) outside .skeinScope(_:id:), that is, after it."
                )
            }
        #endif
    }
#endif
