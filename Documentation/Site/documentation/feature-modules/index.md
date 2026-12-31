---
title: "Split bindings into feature modules"
description: "Give each feature its own module and combine the modules at startup."
group: Guides
order: 1
---

# Split bindings into feature modules

One large module is hard to read when an app grows. Give each feature or layer its own module, and list the modules when you start Skein.

## The types

A screen presents a profile. It needs a repository, and the repository needs a client behind a protocol.

<!-- include: Examples/Sources/ModularComposition/APIClient.swift -->
<!-- include: Examples/Sources/ModularComposition/LiveAPIClient.swift -->
<!-- include: Examples/Sources/ModularComposition/UserRepository.swift -->
<!-- include: Examples/Sources/ModularComposition/ProfilePresenter.swift -->

## One module for each layer

A binding can depend on a binding of another module. The order of the modules does not matter for that.

<!-- include: Examples/Sources/ModularComposition/main.swift -->

To run the program, clone the repository and run `swift run --package-path Examples ModularComposition`.

## Add a module only when you need it

The list of modules is a result builder. It accepts `if`, `switch`, loops, and arrays of modules.

```swift
import Skein

final class Catalog {}
final class Analytics {}

@MainActor func start(analyticsEnabled: Bool) throws {
    try startSkein {
        module {
            single(Catalog.self, using: Catalog.init)
        }
        if analyticsEnabled {
            module {
                single(Analytics.self, using: Analytics.init)
            }
        }
    }
}
```

## Related

[Modules and protocol bindings](/docs/skein-swift/api/skein/documentation/skein/modulesandprotocolbindings/) explains binding keys, duplicate bindings, and how to [replace bindings of a module](/docs/skein-swift/api/skein/documentation/skein/modulesandprotocolbindings/#Test-or-environment-overlays).
