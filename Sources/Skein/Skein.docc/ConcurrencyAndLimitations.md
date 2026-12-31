# Concurrency and isolation

Register services on the main actor, outside any actor, or on your own global actor.

Skein is MainActor-first. The unprefixed `module`, `single`, `factory`, `scoped`, `instance`, and `get` APIs are MainActor-isolated, which makes UI-oriented, non-`Sendable` graphs concise and compiler checked.

```swift
import Skein

@MainActor final class AppPresenter { }

let uiModule = module {
    single(AppPresenter.self, using: AppPresenter.init)
}

@MainActor func present() throws {
    let presenter: AppPresenter = try get()
    _ = presenter
}
```

## Explicit nonisolated bindings

Use the `nonisolated...` APIs when a dependency must be resolved from concurrent code. Services, assisted arguments, dependencies, providers, and disposal callbacks must be `Sendable`.

```swift
struct SharedCache: Sendable { }

let cacheModule = module {
    nonisolatedSingle(SharedCache.self, using: SharedCache.init)
}

let application = try SkeinApplication { cacheModule }
let cache: SharedCache = try application.nonisolatedGet()
```

A MainActor binding may depend on MainActor or nonisolated bindings. A nonisolated binding may depend only on nonisolated bindings.

### Protocol types and Sendable

`Sendable` does not exist at run time, so `any Counter` and `any Counter & Sendable` name the same binding. Skein records whether the service type was `Sendable` when a MainActor binding was declared, and refuses to hand a service declared without it to a caller that requires it:

```swift
protocol Counter: AnyObject { }
final class PlainCounter: Counter { }

let counters = module {
    single((any Counter).self, provider: { _ in PlainCounter() })
}

// Throws a SkeinResolutionError whose underlying error is SkeinError.bindingIsolationMismatch:
// let counter = try await application.actorGet((any Counter & Sendable).self)
```

Declare the binding as `(any Counter & Sendable).self` when callers need a `Sendable` service. The same check applies to assisted arguments passed to a nonisolated binding. Concrete types need no attention, except that a generic helper which registers protocol types or generic types on behalf of its caller must constrain its service type to `Sendable`.

Three MainActor uses trust the caller, because Swift does not tell Skein what they require: `get(_:qualifier:)` with both arguments, `get` with assisted arguments, and the parameters of a constructor passed to `using:`. Name the type there as it was registered. Skein cannot tell a class from its composition with `Sendable` either: do not request `(Base & Sendable).self` when `Base` was registered and is not `Sendable`.

## Custom global actors

App-defined global actors use asynchronous registration and resolution. The declared actor must match the provider's compiler-retained dynamic isolation, and all values crossing the boundary are `Sendable`. `actorSingle`, `actorFactory`, and `actorScoped` need iOS 18, tvOS 18, watchOS 11, or visionOS 2.

```swift
@globalActor actor DatabaseActor {
    static let shared = DatabaseActor()
}

struct Database: Sendable { }

let databaseModule = module {
    actorSingle(Database.self, isolatedTo: DatabaseActor.self, provider: {
        @DatabaseActor _ in Database()
    })
}

let databaseApplication = try SkeinApplication { databaseModule }
let database: Database = try await databaseApplication.actorGet()
```

Custom-actor constructor registrations may resolve Sendable dependencies across isolation domains through async `actorGet`. Skein does not support registrations isolated to an individual actor instance.

## Runtime guarantees and boundaries

- Concurrent async singleton resolution coalesces first creation; a failed creation is retried later. The shared creation runs in a task of its own, so its provider sees neither the task-local values nor the priority of the caller that started it.
- Cancellation of one waiter does not cancel shared singleton creation. A cancelled waiter on a shared custom-actor single or scoped binding stops waiting at once and throws a bare `CancellationError`, not a `SkeinResolutionError`, so `catch is CancellationError` works. The creation keeps running for the remaining waiters, and its result is still cached and disposed as usual. Closing the application or scope does cancel creations still in progress: their waiters fail with a `SkeinResolutionError` whose underlying error is `SkeinError.applicationClosed` or `SkeinError.scopeClosed`, and a provider that ignores cancellation delays closing until it returns. Closing the application cancels the creations in all its scopes at once, then closes the scopes one at a time. More generally, `actorGet` never wraps a `CancellationError` when the calling task is cancelled, including one thrown by a provider that checks for cancellation. A caller that is already cancelled gets a `CancellationError` without running a custom-actor provider.
- Synchronous providers (`single`, `factory`, `scoped`, and their `nonisolated...` counterparts) run without holding any lock, so a provider may resolve through any scope without deadlocking. A single or scoped service is still created exactly once: while one thread runs its provider, another thread that needs the same service blocks until it is created, and a thread that needs a different binding is not affected. Factory resolutions run concurrently. If two threads would each wait for a service the other is creating, the one that would close the cycle fails with `SkeinError.circularDependency` instead of deadlocking. Closing an application or scope waits for the synchronous creations already in progress there and disposes of their services. Closing the application also waits for factory providers already running, whose callers then get `SkeinError.applicationClosed` instead of a service that depends on disposed ones. A slow synchronous provider still blocks every caller of that same binding, including the main actor, so keep synchronous providers fast and move slow initialization into a custom-actor binding (`actorSingle` or `actorScoped`), whose callers await instead of blocking.
- Task-local resolution paths detect cycles across actor hops, while a container-wide wait graph detects cycles between independently started async creations. Neither sees a cycle that passes through `Task.detached` or through another application: such a cycle may hang instead of failing.
- A `Task {}` started by a provider can resolve anything once the provider has returned or thrown, including the provider's own service. While a synchronous provider is still running, such a task waits for the service like any other caller. While a custom-actor provider is still running, including one that called the provider which started the task, Skein cannot tell whether the provider awaits the task, so resolving something that depends on the unfinished service fails with `SkeinError.circularDependency` instead of risking a deadlock. Start the task after the provider's last `await`, or with `Task.detached`, to avoid that.
- Skein protects container state but does not make registered objects internally thread-safe.
- Lifetimes are lazy singleton, factory, and flat typed scope; nested scopes, reflection, property injection, and macros are not provided.
- `SkeinSwiftUI` is the optional Apple-platform adapter.
