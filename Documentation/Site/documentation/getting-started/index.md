---
title: "Getting started"
description: "Add Skein to a package, register two services, and resolve them."
group: Start
---

<a id="register-the-graph-you-mean-to-run"></a>

# Getting started

Add the package, declare how two services are created, and ask for them.

<a id="1-check-requirements-and-add-the-package"></a>

## Add the package

```swift title="Package.swift"
dependencies: [
    .package(url: "https://github.com/modern-swift-dev/skein-swift.git", from: "{{version}}")
]
```

Add the `Skein` product to your target:

```swift title="Package.swift"
.target(
    name: "MyApp",
    dependencies: [.product(name: "Skein", package: "skein-swift")]
)
```

In an Xcode project, add the same URL as a package dependency, and add the `Skein` product to your target.

<a id="2-define-a-module"></a>

## Define a module

A module holds bindings. A binding says which type callers ask for and how to create it. When a service depends on a protocol, register the protocol type, such as `(any Clock).self`.

```swift
import Foundation
import Skein

protocol Clock {
    func now() -> Date
}

final class SystemClock: Clock {
    func now() -> Date { Date() }
}

final class GreetingService {
    private let clock: any Clock

    init(clock: any Clock) {
        self.clock = clock
    }
}

let appModule = module {
    single((any Clock).self, provider: { _ in SystemClock() })
    factory(GreetingService.self, using: GreetingService.init)
}
```

These samples are written as code in `main.swift`. In another file, a global or static module needs `@MainActor`: see [Getting started in the API documentation](/docs/skein-swift/api/skein/documentation/skein/gettingstarted/).

<a id="3-start-and-resolve"></a>

## Start Skein and resolve

`startSkein` installs one application for the whole process. After that, `get` returns services from it.

```swift
try startSkein {
    appModule
}

let greetingService: GreetingService = try get()
let clock = try get((any Clock).self)

stopSkein()
```

Both calls can throw. [Handle setup and resolution errors](/docs/skein-swift/documentation/errors/) shows what to catch.

Call `stopSkein()` at shutdown or at the end of a test. It runs no disposers. See [Lifecycle, validation, and errors](/docs/skein-swift/api/skein/documentation/skein/lifecycleanderrors/) for `stopSkeinAndClose()`, which does.

<a id="4-validate-declared-startup-roots"></a>

## Next steps

- [Check the graph at startup](/docs/skein-swift/documentation/startup-validation/), so that a missing binding fails at launch.
- [Split bindings into feature modules](/docs/skein-swift/documentation/feature-modules/).
- [Use an application that you own](/docs/skein-swift/documentation/own-application/), without the global functions.

To read the API reference in Xcode, download `Skein-Documentation.zip` from the [release page]({{releaseURL}}), unzip it, and open both `.doccarchive` files.
