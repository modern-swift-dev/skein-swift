---
title: "Check the graph at startup"
description: "Mark the services that the app starts from, and fail at launch when one of their dependencies is missing."
group: Guides
order: 7
---

# Check the graph at startup

A missing binding shows up only when something asks for the service. Mark the services that your app starts from as roots. Skein can then check their dependencies at launch.

## The types

A screen model needs the app's configuration.

<!-- include: Examples/Sources/MainActorValidation/AppConfiguration.swift -->
<!-- include: Examples/Sources/MainActorValidation/AccountScreenModel.swift -->

## Start with validation

`startSkein(validation: .declaredRoots)` checks the dependencies of every root, and then creates the eager ones. It is `async`. Without `validation:`, `startSkein` ignores the roots.

<!-- include: Examples/Sources/MainActorValidation/MainActorValidation.swift -->

To run the program, clone the repository and run `swift run --package-path Examples MainActorValidation`.

## Check without creating services

`validateGraph()` checks every root and runs no provider, not even for an eager root. Use it in a test of your production modules.

```swift
import Skein

final class APIClient {}

final class FeedModel {
    init(client: APIClient) {}
}

// The module has no binding for APIClient.
let feed = module {
    factory(FeedModel.self, using: FeedModel.init)
        .root()
}

let application = try SkeinApplication { feed }

do {
    _ = try application.validateGraph()
} catch let GraphValidationError.missingBinding(type, _, path) {
    print("No binding for \(type). Path: \(path)")
}
```

Skein can follow the dependencies of a `using:` registration. It can't look into a `provider:` closure, so it lists such a binding in the report's `opaqueBindings` instead.

## Related

[Declared roots and validated startup](/docs/skein-swift/api/skein/documentation/skein/lifecycleanderrors/#Declared-roots-and-validated-startup) explains the kinds of roots, scope roots, and what happens when startup fails or is cancelled.
