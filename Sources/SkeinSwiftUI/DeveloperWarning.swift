#if canImport(SwiftUI) && DEBUG
    /// Prints the warnings that DEBUG builds give about ignored changes and misplaced modifiers.
    @MainActor enum DeveloperWarning {
        /// Receives every warning. Tests replace it to observe them.
        static var handler: (String) -> Void = { debugPrint($0) }
    }
#endif
