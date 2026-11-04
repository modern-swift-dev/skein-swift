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
        private var hasAdoptedRequest = false
        #if DEBUG
            private var initialApplication: ObjectIdentifier?
            private var initialConfiguration: ResolutionConfiguration?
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
        /// The first call adopts the request's initial result, such as the model of an `instance` request.
        ///
        /// - Parameters:
        ///   - environment: What the wrapper finds in its SwiftUI environment.
        ///   - request: The wrapper's current request.
        /// - Returns: The model that became available during this call, or `nil` when nothing new is available.
        @discardableResult
        func resolveIfNeeded(environment: WrapperEnvironment, request: ResolutionRequest<Model>) -> Model? {
            if !hasAdoptedRequest {
                hasAdoptedRequest = true
                #if DEBUG
                    initialConfiguration = request.configuration
                #endif
                if let initialResult = request.initialResult {
                    result = initialResult
                    return model
                }
            }
            let application = request.usesEnvironment ? environment.application : nil
            if let result, !isRetryable(result) {
                #if DEBUG
                    diagnoseChangedInputs(application: application, configuration: request.configuration)
                #endif
                return nil
            }
            guard request.usesEnvironment else {
                return nil
            }

            #if DEBUG
                initialApplication = application.map(ObjectIdentifier.init)
                initialConfiguration = request.configuration
            #endif
            result = Result { try request.resolve(environment) }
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
            private func diagnoseChangedInputs(application: SkeinApplication?, configuration: ResolutionConfiguration) {
                guard initialApplication != application.map(ObjectIdentifier.init) || initialConfiguration != configuration else {
                    return
                }
                debugPrint("\(wrapperName) retained its original resolution because its Skein application or arguments changed. Use .id(...) to replace it.")
            }
        #endif
    }
#endif
