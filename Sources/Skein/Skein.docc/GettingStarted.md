# Getting started

Add Skein, define a module, and resolve a first service.

Skein needs Swift 6.4 and supports macOS 15, iOS 17, tvOS 17, watchOS 10, visionOS 1, and Linux. Add the package to your Xcode project or Swift Package Manager manifest, then depend on its `Skein` product:

<!-- not compiled: package manifest -->
```swift
.product(name: "Skein", package: "skein-swift")
```

Define a module. A binding declares the type consumers resolve, and its provider receives a `Resolver` for any dependencies it needs.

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

The examples in these guides are written as in `main.swift`. In any other file, a global or static module needs `@MainActor`, as in `@MainActor let appModule = module { ... }`, unless your target uses MainActor as its default isolation.

Start the global container before resolving services. Use the contextual type with `get()` when Swift can infer it, or supply the type explicitly.

```swift
try startSkein {
    appModule
}

let greetingService: GreetingService = try get()
let clock = try get((any Clock).self)

// Call during orderly application shutdown or test teardown.
stopSkein()
```

`stopSkein()` uninstalls the application without running disposers. Use `await stopSkeinAndClose()` when services hold resources that must be disposed. See <doc:LifecycleAndErrors>.

The unprefixed registration and resolution APIs are MainActor-isolated. `get`, `startSkein`, and binding providers can throw. See <doc:LifecycleAndErrors> for the errors to handle.
