import Foundation

/// Runs async work under a time limit, so that a deadlock fails one test instead of hanging the suite.
enum TimeLimit {
    /// Thrown when the work did not finish in time. The work is abandoned, not cancelled.
    struct Exceeded: Error {}

    /// Runs `operation` in its own detached task and returns its result.
    ///
    /// - Parameters:
    ///   - seconds: How long to wait before giving up.
    ///   - operation: The work that must finish.
    /// - Returns: The value `operation` returned.
    /// - Throws: ``Exceeded`` after `seconds`, or the error `operation` threw.
    static func run<Value: Sendable>(
        seconds: Double = 10,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let outcome = LockedValue<Result<Value, Error>>()
        Task.detached {
            do {
                outcome.value = try await .success(operation())
            } catch {
                outcome.value = .failure(error)
            }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let result = outcome.value {
                return try result.get()
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        throw Exceeded()
    }
}
