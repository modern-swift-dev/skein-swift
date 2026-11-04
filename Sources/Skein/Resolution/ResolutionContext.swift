/// Stores the dependency-resolution trace associated with a task.
package enum ResolutionContext {
    /// The resolution path active in the current task, or `nil` outside resolution.
    @TaskLocal package static var trace: ResolutionTrace?
}
