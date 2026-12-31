# Applications, assisted factories, scopes, and disposal

Own separate containers, pass arguments to factories, limit a service to a scope, and release resources.

## Own an application

`SkeinApplication` is an independently owned container. Use it for tests, previews, or multiple compositions in one process. Its singleton cache and resolution state are isolated from every other application and from the global convenience API.

```swift
import Skein

final class APIClient { }

let application = try SkeinApplication {
    module {
        single(APIClient.self, using: APIClient.init)
    }
}

let client: APIClient = try application.get()
```

Validated construction uses binding-owned roots and `try await SkeinApplication(validation: .declaredRoots)`. The global startup APIs remain available for applications that deliberately use one process-wide composition.

## Typed assisted factories

Use an assisted factory when construction needs one runtime value. The static argument type at the call site is part of the binding identity, so ordinary and multiple assisted factories for the same service and qualifier can coexist. Assisted bindings are factories and can only be resolved at a call site, not from another provider.

<!-- separate example -->
```swift
import Skein

struct UserID: Hashable { let value: String }

final class UserPresenter {
    init(id: UserID) { }
}

let features = module {
    factory(UserPresenter.self, arguments: UserID.self, using: UserPresenter.init)
}

let application = try SkeinApplication { features }
let presenter: UserPresenter = try application.get(arguments: UserID(value: "42"))
```

A subclass value passed through a base-class variable selects the factory registered for that base class. Optional arguments retain their optional type, including when the value is `nil`.

Name the argument type with `as:` when the factory is registered for a protocol. Swift 6 passes an `any Session` value to a generic function as its concrete type, so without `as:` the lookup misses the factory registered for `any Session`, or finds one registered for the concrete type:

<!-- separate example -->
```swift
import Skein

protocol Session { }
final class LiveSession: Session { }

final class SessionPresenter {
    init(session: any Session) { }
}

let features = module {
    factory(SessionPresenter.self, arguments: (any Session).self, using: SessionPresenter.init)
}

let application = try SkeinApplication { features }
let session: any Session = LiveSession()
let presenter = try application.get(SessionPresenter.self, arguments: session, as: (any Session).self)
```

`nonisolatedGet`, `actorGet`, scopes, and the global functions accept `as:` too. When no factory matches, the `SkeinResolutionError` lists the argument types that are registered in `registeredArgumentTypes`; the last frame of its `path` has the requested one.

The unprefixed factory and resolution APIs are MainActor-isolated. An assisted provider is a closure that takes the resolver first and the arguments second, labelled `provider:` or written as a trailing closure. A constructor-based assisted factory spells `using:`.

Initializer references include parameters that have Swift default values. Skein therefore treats those parameters as constructor dependencies. When a default should remain in effect, pass a forwarding closure that omits it instead of passing the initializer directly.

## Flat typed scopes

Declare a marker type, register `scoped` dependencies for it, then create a scope with a hashable, sendable ID. A scope inherits root bindings, shares root singletons, creates factories normally, and caches its scoped bindings until it closes. A scoped registration shadows a root binding with the same type and qualifier inside a matching scope.

<!-- separate example -->
```swift
import Skein

struct UserScope: SkeinScope { }

final class UserSession { }

let definitions = module {
    scoped(UserSession.self, scope: UserScope.self, provider: { _ in UserSession() })
}

let application = try SkeinApplication { definitions }
let scope = try application.createScope(UserScope.self, id: "user-42")
let session: UserSession = try scope.get()
```

Once closing begins, all resolution through that scope fails, including inherited root and assisted bindings. Closing a scope leaves application-owned singletons available through the application.

Scopes can be created from any isolation. Only one active `(scope type, ID)` pair is allowed. IDs compare as `AnyHashable`, so `1` and `Int64(1)` are the same ID. A scope frees its ID as soon as it begins closing, so a replacement with the same ID can be created while the previous scope is still disposing; their lifetimes may briefly overlap. Scopes are flat: one scope cannot depend on bindings from another scope, and root bindings cannot depend on scoped bindings.

To supply an existing Sendable value, use `application.createScope(_:id:seeding:as:qualifier:)`. Register a scoped binding for the service type in the same scope kind first, and name that type with `as:`, plus its qualifier when the binding is qualified. The seed replaces the provider result for this scope, and the binding's disposer runs when the scope closes. This lets integrations inject an externally created context while preserving scope ownership and cleanup. When every scope is seeded, register the binding with a closure provider: validation cannot know that a constructor (`using:`) will never run, and rejects its missing dependencies if a declared root reaches it.

<!-- separate example -->
```swift
import Skein

struct UserScope: SkeinScope { }

protocol Session: Sendable { }
final class LiveSession: Session { }

let definitions = module {
    nonisolatedScoped(UserScope.self, (any Session).self) { _ in LiveSession() }
}

let application = try SkeinApplication { definitions }
let session: any Session = LiveSession()
let scope = try application.createScope(
    UserScope.self, id: "user-42", seeding: session, as: (any Session).self
)
```

### Scope ownership

An application owns every scope it creates until that scope is closed. It keeps the scope and its cached services in memory even when no caller still references the scope, which guarantees that their disposers eventually run. Close each scope when its work finishes: in a long-running app, scopes that are never closed accumulate until the application closes. Closing the application closes any scopes that are still open, and waits for scopes that are still closing to finish disposal. An application with open scopes must be closed: dropping the last reference to it leaks the application, its scopes, and their services, and no disposer runs.

## Async disposal

`single` and `scoped` accept MainActor asynchronous `onClose` callbacks. Their `nonisolated...` and `actor...` counterparts retain the selected isolation. `close()` is async, idempotent, and disposes successfully created values once in reverse creation order. The owning application or scope releases each cached reference after its disposal finishes, so disposed values need not remain in memory while later callbacks run. References retained by callers or other services still determine when a value is deallocated. When Skein holds the last reference to a MainActor service, closing releases it on the main actor, so its `deinit` runs there. Other services are released wherever disposal happens to run.

Disposal runs in a task of its own. Cancelling the task that called `close()` does not cancel the disposers, so they can finish asynchronous work such as writing a file, and the call still waits for them.

Factories have no `onClose`: Skein does not keep the services they create, so their callers release them. A factory provider running when the application closes delays disposal until it returns (a custom-actor one is cancelled first), and its caller gets `SkeinError.applicationClosed`. Factories belong to the application, also when a scope resolves them, so closing a scope does not wait for them: if you pass a scoped service to an assisted factory, close the scope after the factory has returned.

<!-- separate example -->
```swift
import Skein

@MainActor final class Connection {
    func disconnect() async { }
}

let definitions = module {
    single(Connection.self, onClose: { connection in
        await connection.disconnect()
    }, provider: { _ in Connection() })
}

let application = try SkeinApplication { definitions }
_ = try application.get(Connection.self)
await application.close()
```

A provider or disposer may itself close or stop the application or scope it belongs to, for example when signing in fails. Closing waits for that provider or disposer, so its call to `close()` or `stopSkeinAndClose()` cannot wait for closing: it returns once closing has begun, and disposal finishes after the provider or disposer has returned. Any other caller, including a `Task {}` started by a disposer, waits until disposal has finished.

Disposers may also close other scopes and applications, even ones that are already closing. A disposer waits for the other owner unless that owner is waiting for it, so overlapping closes always finish. In particular, a scope disposer that closes the application does not wait: all of the scope's services are disposed first, then the application's singles. Call `close()` in the disposer itself. An `async let` or task-group child of the disposer counts as any other caller, so it would wait for a disposal that cannot finish before it.

`stopSkein()` only *stops* the process-wide application: it uninstalls it without *closing* it, so the installed application's disposers do not run. Use `await stopSkeinAndClose()` to stop and close the global application, awaiting disposal of its cached resources. See <doc:LifecycleAndErrors>.

SwiftUI view-hierarchy integration is documented in the separate `SkeinSwiftUI` documentation archive.
