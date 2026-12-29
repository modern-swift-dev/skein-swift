extension Task where Success == Void, Failure == Never {
    /// Waits for the work this task performs, unless that work waits for the running code.
    ///
    /// - Parameter node: The work the task performs.
    func finish(waitingFor node: WaitNode) async {
        guard let wait = try? WaitGraph.shared.begin(waitingFor: node) else {
            return
        }
        defer { WaitGraph.shared.end(wait) }
        await value
    }
}
