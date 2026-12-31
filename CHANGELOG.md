# Changelog

## 1.3.0 (2026-12-30)

### Behaviour changes

- A MainActor service declared under a type that is not `Sendable` can no longer be requested as `Sendable`. `any P` and `any P & Sendable` are the same type at run time, so `actorGet((any P & Sendable).self)` used to return a service registered as `any P`, which could then be used off the main actor. It now fails with `SkeinError.bindingIsolationMismatch`, as do `get(_:)` and `get(qualifier:)`. Startup validation reports custom-actor constructors with such a dependency. Code that starts to fail should register the service as `(any P & Sendable).self`. A generic helper that registers protocol types or generic types needs a `Sendable` constraint on its service type; one that registers concrete types is unaffected.
- `get(_:arguments:)` no longer passes arguments that are not `Sendable` to a nonisolated factory registered with the `Sendable` form of the same protocol type. It fails with `SkeinError.bindingIsolationMismatch`.
- A binding that replaces a declared root through `overriding(_:)` is now a root with the same policy, unless it declares its own. Previously the root silently disappeared: validation passed on a broken graph, and an eager root was no longer created at startup. Applications with such overlays may start failing on real graph errors.
- A failing eager root makes startup throw a `SkeinResolutionError` that names the root, with the provider's error in `underlying`, as other resolution failures do. Startup previously threw the provider's error itself, so code that catches a provider error from `startSkein(validation:_:)` or `SkeinApplication(validation:_:)` must read `underlying`. A cancelled startup still throws a bare `CancellationError`.

### Additions

- The MainActor registration functions have overloads for `Sendable` services, and the MainActor resolution functions have overloads for `Sendable` services or arguments. Swift selects them automatically; existing calls compile unchanged.
- `get`, `nonisolatedGet`, `actorGet` and the SkeinSwiftUI `resolving` functions accept `as:` to name the type of assisted arguments, for example `get(Presenter.self, arguments: session, as: (any Session).self)`. In Swift 6 mode, an `any Session` value alone selects the binding for its concrete type.
- `SkeinResolutionError.registeredArgumentTypes` lists the argument types a service has assisted bindings for when none matches the request.
- An empty scope can be created from any isolation, as a seeded one already could: `createScope(_:id:)` is no longer isolated to the main actor. Existing calls compile unchanged; an `await` that is no longer needed produces a warning.
- DEBUG builds warn when `.skeinScope` keeps a scope although the environment's application changed, and when its ID changes after creating the scope failed. The guide shows how to replace the application together with `.id(...)`.

### Fixes

- A provider or disposer that closes or stops its own scope, application or validated startup no longer hangs forever, along with every later `close()`. The call begins closing and returns; disposal finishes once that provider or disposer has returned. `startSkeinIfNeeded(validation:_:)` called from an eager root's provider returns `false` instead of waiting for its own startup.
- Closing no longer deadlocks when disposers close scopes or applications that another task is already closing, such as a scope disposer that closes the application, or two scopes that close each other. A scope disposer that closes the application no longer has the application's singles disposed before the scope's remaining services.
- A cycle between custom-actor creations is reported even when one of several waits for the same service has ended, for example an `async let` that is never awaited. It previously hung.
- `actorGet` from a task that is already cancelled no longer runs a custom-actor provider. It threw `CancellationError` before too, but still created and cached the service.
- A `Task {}` started by a provider no longer fails with a false `circularDependency` when it later resolves the provider's own service, or something that depends on it. It can also retry a resolution that failed. The resolution path it inherits now ends when the provider returns, so its errors no longer list providers that have finished. While a custom-actor provider is still running, a task it started is still assumed to be awaited.
- `close()` always closes an application or scope. An owner created in a `Task {}` that an earlier owner's disposer or provider started could reuse the freed owner's memory address and be mistaken for it: `close()` then returned at once without disposing of anything, and resolving a scoped service failed with a false `circularDependency`. View-owned scopes were affected too.
- A `Task {}` started by a disposer that closes the disposer's own application or scope now waits for that disposal to finish, like any other caller. It previously returned at once.
- Closing an application waits for the factory providers still running, and cancels custom-actor ones, before disposing of anything they may use. Their callers get `SkeinError.applicationClosed`. A synchronous factory could previously return a service whose dependencies were already disposed. Closing also cancels custom-actor creations in every scope at once, instead of when each scope's turn comes.
- Every `stopSkeinAndClose()` call waits until disposal has finished. A second concurrent call, or one after `stopSkein()` cancelled a validated startup, previously returned while disposers were still running.
- Disposers run to completion when the task that closes the application or scope is cancelled, and when a validated startup is cancelled or stopped. They previously inherited that cancellation, so a disposer that flushed a file or called a server was cut short.
- Closing releases MainActor services on the main actor, with or without a disposer. The `deinit` of a service whose last reference was Skein's previously ran on another thread, where `MainActor.assumeIsolated` crashes.
- An assisted factory written with a trailing closure that ignores its resolver, such as `factory(Page.self, arguments: Int.self) { _, id in Page(id) }`, is registered as a provider. Swift previously chose the `using:` form, and resolution failed with a missing binding for `Any.Type`.
- A duplicate registration in a module passed to `overriding(_:)` is reported with its own type and source locations. The error previously blamed a valid override.
- A scope kind passed as a superclass metatype means that superclass everywhere. Registration and scope creation previously used the metatype's value while resolution used its static type, so a seed could be accepted and then never found, or a valid one rejected.
- Startup validation reports a dependency that breaks a lifetime or isolation rule as such, even when it is also part of a loop. It previously reported `circularDependency` or the real fault depending on which binding was the root.
- Callers that share a failed custom-actor creation each get an error path that starts with their own request, instead of the first caller's.
- A circular dependency between threads lists every binding in the loop. Factories between the singles were missing.
- `SkeinError.actorIsolationMismatch` names the actual actor instead of printing a memory address, and says whether the provider or the disposer is wrong. Its `actual` value is no longer `nil` for a closure without an isolation.
- The error for a view-owned scope that finds no application says to apply `.skeinApplication(_:)` outside `.skeinScope(_:id:)`, and DEBUG builds warn about the wrong order.
- A wrapper that switches to `.instance(model)` while it holds a `missingApplication` or `missingScope` failure adopts the model.
- The DEBUG warning about ignored changes names the input that changed, is printed once per change, notices a different instance of a class passed as arguments, optional or not, and is no longer printed by an `in:` wrapper for an application it does not use.
- Every Swift example in the README, the guides and the site compiles in Swift 6 mode, and `make check-documentation-examples` keeps it so. The guides now state the toolchain and platform requirements correctly, and document several limits, such as having to close an application that has open scopes.
- `make setup` installs only the tools this project uses. It no longer upgrades, cleans up or removes other Homebrew packages.

## 1.2.0 (2026-12-24)

### Fixes

- A single or factory provider that resolves through a scope no longer deadlocks when another thread creates a service in that scope or closes it. Synchronous providers no longer run under any lock (see Behaviour changes).
- The synchronous `startSkeinIfNeeded` no longer replaces an application that its own builder installed. It now keeps that application and returns `false`.
- The validated `startSkein(validation:_:)` and `startSkeinIfNeeded(validation:_:)` no longer replace an application that their own builder installed or began starting, which leaked that application undisposed. `startSkeinIfNeeded` now keeps it and returns `false`; `startSkein` throws `SkeinError.alreadyStarted`.
- A custom-actor single or scoped creation that fails after all its waiters were cancelled is now retried by the next resolution. Previously the next caller received the old failure without the provider running again.
- `stopSkeinAndClose()` called during a validated startup now awaits the cancelled startup, including disposal of the services its eager roots already created. It previously returned while that disposal was still pending.

### Changes

- Skein requires Swift 6.4.
- `SkeinApplication.createScope` declares `throws(SkeinError)` in all three overloads, so callers can catch its failures without casting. Existing call sites compile unchanged.

### Behaviour changes

- Synchronous providers (`single`, `factory`, `scoped` and their `nonisolated...` forms) no longer run while the application's lock, or a scope's lock, is held. A slow provider on one thread no longer blocks other threads, including the main actor, that resolve or create *other* bindings of that application or its scopes, and factory resolutions run concurrently. Each single or scoped service is still created exactly once: a thread that needs a service another thread is creating waits for it. Two threads that would each wait for a service the other is creating now fail with `SkeinError.circularDependency` instead of deadlocking. Closing waits for synchronous creations already in progress and disposes of their services.
- Closing an application or scope now cancels the custom-actor creations still in progress there before awaiting them. A provider that honours cancellation no longer keeps `close()` waiting, and callers waiting for such a creation fail with `SkeinError.applicationClosed` or `SkeinError.scopeClosed` as the underlying error. A provider that ignores cancellation still runs to completion and its result is disposed.

### Performance

- Resolving an already-created single or scoped service is about 2.4× faster: each lookup now does one hash lookup and copies no large values. Bindings, qualifier keys and cached services are stored behind single references, and non-assisted resolution no longer builds generic metadata on every call.
- A view using `SkeinState` or `SkeinStateObject` is no longer re-evaluated every time its parent updates. The wrappers' storage previously looked like a new input to SwiftUI on every parent update, which defeated SwiftUI's unchanged-input check.
- Nested resolution no longer copies the whole dependency path at every level. Factory resolution is about 15% faster.
- In DEBUG builds, `SkeinState` and `SkeinStateObject` no longer build a `String(reflecting:)` description of `Equatable` assisted arguments or of qualifiers every time the wrapper is created. They compare them with `==` instead to detect ignored input changes. Other arguments are still compared by description.
- Waiting for a shared custom-actor single or scoped creation no longer starts a helper task per waiter. A cancelled waiter no longer leaves a task running until the creation finishes.
- The synchronous `startSkeinIfNeeded` builds the application without holding the process-wide lock, so other threads, such as nonisolated resolution or `isSkeinStarted`, are no longer blocked while modules are built.
- `.skeinScope` creates its internal scope owner once per view identity with every SDK. Built with SDKs before Xcode 27, it previously allocated a new owner, with a new UUID, on every update of the parent view.

## 1.1.0 (2026-10-31)

### Source-breaking changes

- Scoped bindings may now be declared as structural scope roots with `.root()` or `.root(.structural)`, so validated startup checks scoped dependency graphs ([ADR-0001](docs/adr/0001-scoped-bindings-as-structural-scope-roots.md)). This changes `SkeinError`:
  - **Added** `SkeinError.eagerScopedRoot(type:qualifier:)`, thrown at application construction for `.root(.eager)` on a scoped binding. Exhaustive `switch` statements over `SkeinError` must handle the new case.
  - **Removed** `SkeinError.scopedBindingCannotBeRoot(type:qualifier:)`. Code that matches this case no longer compiles; match `eagerScopedRoot` instead.
- `SkeinSwiftUIError` has two new cases, `missingScope(scope:)` and `scopeCreationFailed(scope:underlying:)`, for view-owned scopes. Exhaustive `switch` statements over `SkeinSwiftUIError` must handle them.

### Additions

- `SkeinApplication.createScope(_:id:seeding:as:qualifier:)` keys a seed by an explicit service type and optional qualifier, so an existential such as `any Session` can seed a protocol-typed scoped binding, and qualified scoped bindings can be seeded.
- Constructor registrations for scoped bindings: `scoped`, `nonisolatedScoped`, and `actorScoped` accept `using:` in both argument orders. They record their dependency edges, so a scope root registered this way is fully validated at startup.
- `SkeinState`, a SwiftUI property wrapper for `@Observable` models, with the same resolution, retry and error rules as `SkeinStateObject`.
- View-owned scopes: `.skeinScope(_:id:)` and `.skeinScope(_:id:seeding:as:qualifier:)` give a view a scope for the lifetime of its SwiftUI identity, and `.resolving(in:)` on `SkeinStateObject` and `SkeinState` resolves from it.

### Deprecations

- `SkeinApplication.createScope(_:id:seeding:)` is deprecated in favour of `createScope(_:id:seeding:as:qualifier:)`. Its behaviour is unchanged: the seed is keyed by the argument's static type.

### Behaviour changes

- A cancelled `actorGet` waiter on a shared custom-actor single or scoped creation now throws a bare `CancellationError` immediately instead of waiting for the creation to finish. More generally, `actorGet` no longer wraps a `CancellationError` in `SkeinResolutionError` when the calling task is cancelled. The shared creation keeps running for other waiters.
- `SkeinStateObject` forwards a model's `objectWillChange` synchronously when the model publishes on the main thread, so SwiftUI sees the change before the mutation and keeps transaction and animation context. Models that publish from other threads are still forwarded on the main queue.
- `SkeinStateObject` now retries a `SkeinSwiftUIError.missingApplication` failure once an application appears in the environment. Successful results and provider failures are still kept for the view's identity.
- A scope frees its `(kind, ID)` slot as soon as it begins closing, so a replacement with the same kind and ID can be created while the previous scope is still disposing, instead of throwing `duplicateScope`. Closing the application still waits for scopes that are mid-close.

### Fixes

- Validated global startup now closes the candidate application, running its eager roots' disposers, when the startup is cancelled or superseded before it is published.
