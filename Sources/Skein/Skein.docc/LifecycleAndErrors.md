# Lifecycle, validation, and errors

Start and stop the global application, validate its graph, and handle errors.

The global API owns one optional default application. List modules directly in its builder:

```swift
import Skein

final class APIClient { }

final class FeatureService {
    init(client: APIClient) { }
}

let appModule = module {
    single(APIClient.self, using: APIClient.init)
}

let featureModule = module {
    factory(FeatureService.self, using: FeatureService.init)
}

try startSkein {
    appModule
    featureModule
}
defer { stopSkein() }

let service: FeatureService = try get()
```

*Stopping* uninstalls the process-wide application; *closing* disposes an application's cached services and open scopes. `stopSkein()` only stops: the installed application's disposers never run, and its cached services are released without disposal, even if Skein is started again. A validated startup that is still in progress is different: `stopSkein()` cancels it, and the cancelled startup closes its application, so disposers do run. Skipping disposal is acceptable at process exit or in tests that hold no disposable resources. Use `await stopSkeinAndClose()` to stop and close, awaiting disposal. Concurrent calls all wait for the same disposal (a provider or disposer that calls it is the exception, see <doc:ApplicationsAssistedFactoriesScopesAndDisposal#Async-disposal>), and Skein can be started again before it has finished. `isSkeinStarted` is a snapshot; `startSkeinIfNeeded` atomically installs only the first candidate and does not evaluate later builders.

## Declared roots and validated startup

Attach root policy to the binding that owns it. Validated startup walks the dependency graph from every *declared root*:

- A *structural root* (`.root()` or `.root(.structural)`) is checked from constructor metadata without creating any service.
- An *eager root* (`.root(.eager)`) is structurally validated first, then resolved sequentially in declaration order. Only single and factory bindings may be eager roots.
- A *scope root* is a structural root on a scoped binding. It is validated from the point of view of its scope kind: its dependencies resolve to scoped bindings of the same kind first, then to single and factory bindings, as they do at runtime.

```swift
let eagerModule = module {
    factory(FeatureService.self, using: FeatureService.init)
        .root(.eager)
}

let application = try await SkeinApplication(validation: .declaredRoots) {
    appModule
    eagerModule
}
print(application.startupValidationReport?.opaqueBindings ?? [])
```

Validated global startup is also async and publishes nothing after a validation failure:

```swift
let installed = try await startSkeinIfNeeded(validation: .declaredRoots) {
    appModule
    featureModule
}
```

Startup runs in a task of its own that `stopSkein()` and `stopSkeinAndClose()` cancel. Cancelling the task that called `startSkein` does not cancel startup.

After global publication, `currentSkeinValidationReport` exposes the installed application's report under the lifecycle lock and returns `nil` after stop.

Opaque closure providers appear in the validation report but are not failures. Constructor registrations expose all parameter-pack edges. Structural assisted roots are allowed; eager assisted roots are rejected with `SkeinError.eagerAssistedRoot`.

### Scope roots

Mark a scoped binding as a structural root to validate its graph at startup. No provider runs, and the scope root is reported like any other root. Register it with a constructor (`using:`) so its dependency edges are known:

```swift
enum SessionScope: SkeinScope { }

final class SessionModel {
    init(client: APIClient) { }
}

let sessionModule = module {
    single(APIClient.self, using: APIClient.init)
    scoped(SessionScope.self, SessionModel.self, using: SessionModel.init)
        .root()
}
```

A missing dependency fails with `GraphValidationError.missingBinding`, a dependency on another scope kind's binding fails with `crossScopeDependency`, and an isolation violation fails with `isolationMismatch`. A scoped binding registered with a closure provider is opaque: it appears in `opaqueBindings`, and its dependencies are not traversed.

Scope roots cannot be eager, because no scope exists at startup: `.root(.eager)` on a scoped binding makes application construction throw `SkeinError.eagerScopedRoot`. A single or factory root that depends on a scoped binding still fails with `GraphValidationError.rootDependsOnScopedBinding`.

## Errors and diagnostics

Lifecycle failures are direct `SkeinError` values. Resolution failures are `SkeinResolutionError`, which contains the underlying error and source-aware path frames. The path starts with the caller's own request: callers that share one custom-actor creation each get their own path when it fails. An eager root that cannot be created fails startup with a `SkeinResolutionError` too. Invalid compositions fail with typed configuration errors. Isolation mismatches identify the required and actual binding isolation. Two more failures are not wrapped: validation throws a `GraphValidationError`, and cancellation throws a bare `CancellationError`. A caller gets it when it is cancelled during `actorGet` or `SkeinApplication(validation:)`, or when `stopSkein()` or `stopSkeinAndClose()` cancels a global validated startup.

If eager startup fails or is cancelled, initialization awaits disposal of successfully cached services before throwing. Provider side effects outside managed singleton and scope resources are not rolled back. After successful startup, eager singles remain cached; eager factories run during startup and again on later resolution.
