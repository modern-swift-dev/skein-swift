/// Thrown instead of starting a wait that would never end.
package struct WaitCycle: Error {
    /// The work along the cycle. It starts and ends with the work that wanted to wait.
    package let path: [WaitNode]
}
