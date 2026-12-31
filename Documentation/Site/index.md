---
title: "Skein"
description: "A type-safe dependency-injection container for Swift. Its default API runs on the main actor."
---

<a id="make-the-graph-explicit"></a>
<a id="capabilities"></a>
<a id="platform-support"></a>
<a id="skein-120"></a>
<a id="fixes"></a>
<a id="changes"></a>
<a id="behaviour-changes"></a>
<a id="performance"></a>

In an app, services need other services. A screen needs a repository, the repository needs a client, and the client needs a configuration. When you create each chain by hand, the same setup code appears in many places. You also have to decide in each place whether two parts of the app share an object.

Skein is a dependency-injection container. You declare once how to create each service and how long it lives. Then you ask for a service by its type, and Skein creates its dependencies too. The name comes from a skein, a length of thread gathered into one bundle.

<a id="pick-a-lifetime-where-the-dependency-is-declared"></a>

```swift title="main.swift"
import Skein

protocol HTTPClient {}
final class URLSessionClient: HTTPClient {}

final class UserService {
    init(client: any HTTPClient) {}
}

let appModule = module {
    single((any HTTPClient).self, provider: { _ in URLSessionClient() })
    factory(UserService.self, using: UserService.init)
}

try startSkein { appModule }
let service: UserService = try get()
stopSkein()
```

A `single` is created once, when something first asks for it. A `factory` is created again each time. [Bindings and lifetimes](/docs/skein-swift/api/skein/documentation/skein/bindingsandlifetimes/) explains both, and the `scoped` lifetime.

<a id="mainactor-first-explicit-when-it-is-not"></a>

The names in this example, without a prefix, work on the main actor, so UI services do not have to be `Sendable`. For other code, there are `nonisolated` and `actor` forms. See [Concurrency and isolation](/docs/skein-swift/api/skein/documentation/skein/concurrencyandlimitations/).

## When not to use it

- **The program is small.** If a few initializers in one place create everything, pass the values by hand. The compiler then checks that nothing is missing.
- **You need the compiler to check the whole graph.** Skein finds a missing binding while the program runs: when you resolve the service, or at startup for [declared roots](/docs/skein-swift/documentation/startup-validation/).
- **Only SwiftUI views need the value.** `@Environment` can be enough.
- **You want property injection, reflection, macros, or nested scopes.** Skein has none of them.

For a Vapor server, add [SkeinVapor](/docs/skein-vapor/).

## Compared with passing dependencies by hand

The platform has two usual ways to hand a service to the code that needs it: initializer parameters, which you pass by hand, and `@Environment` in SwiftUI.

| | By hand | Skein |
| --- | --- | --- |
| Who can receive a value | Initializers: any code. `@Environment`: views and other SwiftUI types | Any code |
| A value is missing | An initializer call does not compile. `@Environment` stops the app for a required object, or uses the default of a custom key | Resolution throws. Validated startup can find it earlier |
| Sharing and new instances | You write it | `single`, `factory`, and `scoped` bindings |
| Releasing resources | You write it | `close()` runs the disposers |
| Setup | None | A package, modules, and an application |

<a id="getting-started"></a>
<a id="runnable-examples"></a>
<a id="source-and-docs"></a>

## Next steps

- [Get started](/docs/skein-swift/documentation/getting-started/): add the package and resolve a first service.
- [Split bindings into feature modules](/docs/skein-swift/documentation/feature-modules/): grow beyond one module.
- [Use Skein in SwiftUI](/docs/skein-swift/documentation/swiftui/): show resolved models in views.
- [Replace a service in a test](/docs/skein-swift/documentation/testing/): run the code with a fake.
