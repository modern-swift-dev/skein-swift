---
title: "Register two values of one type"
description: "Tell bindings of the same type apart with a qualifier."
group: Guides
order: 5
---

# Register two values of one type

An app can need two values of one type, such as a production address and a staging address. Give each binding a qualifier, and use the same qualifier to resolve it.

## The types

An enum that conforms to `SkeinQualifier` names the two values.

<!-- include: Examples/Sources/QualifiedBindings/ServiceEndpoint.swift -->
<!-- include: Examples/Sources/QualifiedBindings/ServiceEnvironment.swift -->

## Register and resolve

<!-- include: Examples/Sources/QualifiedBindings/main.swift -->

To run the program, clone the repository and run `swift run --package-path Examples QualifiedBindings`.

## Depend on a qualified binding

`using:` takes unqualified dependencies only. Use a `provider:` closure to ask for a qualified one.

```swift
import Skein

struct Endpoint: Sendable {
    let host: String
}

enum Stage: SkeinQualifier {
    case production
}

final class UploadClient {
    init(endpoint: Endpoint) {}
}

let uploads = module {
    single(Endpoint.self, qualifier: Stage.production, provider: { _ in
        Endpoint(host: "api.example.com")
    })
    factory(UploadClient.self, provider: { resolver in
        UploadClient(endpoint: try resolver.get(Endpoint.self, qualifier: Stage.production))
    })
}
```

## Related

[Qualifiers](/docs/skein-swift/api/skein/documentation/skein/qualifiers/) explains how Skein compares them.
