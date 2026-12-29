private struct ModuleBindingIdentity: Hashable {
    let key: BindingKey
    let scopeType: ObjectIdentifier?

    init(_ binding: Binding) {
        key = binding.key
        if case let .scoped(type, _) = binding.lifetime {
            scopeType = type
        } else {
            scopeType = nil
        }
    }
}

public extension Module {
    /// Returns a new module in which overlay bindings replace exact matches.
    /// Both input modules remain unchanged.
    ///
    /// A binding that replaces a declared root is a root with the same policy, unless it declares its
    /// own with ``Binding/root(_:fileID:line:)``. Replacing a root therefore keeps it validated, and
    /// keeps an eager root created at startup.
    ///
    /// Duplicates within either module are kept, so creating the application still reports them.
    ///
    /// - Parameter overlay: The module whose matching bindings take precedence.
    /// - Returns: A module containing retained base bindings followed by overlay bindings.
    func overriding(_ overlay: Module) -> Module {
        let base = Dictionary(grouping: bindings, by: ModuleBindingIdentity.init)
        let overlayIdentities = Set(overlay.bindings.lazy.map(ModuleBindingIdentity.init))

        let retainedBase = bindings.filter {
            let identity = ModuleBindingIdentity($0)
            return !overlayIdentities.contains(identity) || base[identity, default: []].count > 1
        }
        let overrides = overlay.bindings.map { binding in
            guard binding.rootPolicy == nil,
                  let replaced = base[ModuleBindingIdentity(binding)]?.first,
                  let policy = replaced.rootPolicy, let source = replaced.rootSource else {
                return binding
            }
            return binding.root(policy, fileID: source.fileID, line: source.line)
        }
        return Module(bindings: retainedBase + overrides)
    }
}
