---
title: "Handle setup and resolution errors"
description: "Catch a provider's error, find a missing binding, and print the dependency path."
group: Guides
order: 4
---

# Handle setup and resolution errors

Starting Skein fails when a registration is invalid, such as a duplicate (`SkeinConfigurationError`), or when Skein is already started (`SkeinError.alreadyStarted`). [Validation](/docs/skein-swift/documentation/startup-validation/) finds more problems at startup.

Resolving a service fails when a provider throws or a binding is missing. This usually gives a `SkeinResolutionError`, and its `underlying` property holds the cause. Some failures, such as a call before `startSkein`, have other types.

## Catch the cause

This program asks for a service before startup, catches the error of a provider, tries again, and asks for a type that has no binding.

<!-- include: Examples/Sources/ErrorHandling/Attempts.swift -->
<!-- include: Examples/Sources/ErrorHandling/ConnectionError.swift -->
<!-- include: Examples/Sources/ErrorHandling/main.swift -->

The second request for the `String` runs the provider again, because a `single` that failed is not cached. To run the program, clone the repository and run `swift run --package-path Examples ErrorHandling`.

## Print the dependency path

`path` lists what was being created, from your request to the failure. Each frame also has the file and line of the registration, when Skein knows it.

```swift
import Skein

struct SessionExpired: Error {}
final class Session {}

final class Profile {
    init(session: Session) {}
}

let account = module {
    factory(Session.self, provider: { _ -> Session in throw SessionExpired() })
    factory(Profile.self, using: Profile.init)
}

let application = try SkeinApplication { account }

do {
    let profile: Profile = try application.get()
    print(profile)
} catch let error as SkeinResolutionError {
    print("Cause: \(error.underlying)")
    for frame in error.path {
        let place = frame.registration.map { "\($0.fileID):\($0.line)" } ?? "unknown"
        print("\(frame.type), registered at \(place)")
    }
}
```

The output lists `Profile` and then `Session`.

## Related

[Errors and diagnostics](/docs/skein-swift/api/skein/documentation/skein/lifecycleanderrors/#Errors-and-diagnostics) says which failures are not a `SkeinResolutionError`.
