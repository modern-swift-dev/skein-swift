---
title: "Use an application that you own"
description: "Create a container without global state, and resolve singles, factories, assisted factories, and scoped services from it."
group: Guides
order: 6
---

# Use an application that you own

`startSkein` installs one application for the whole process. Create a `SkeinApplication` yourself when you want to pass it to the code that uses it, or when you need more than one.

## The types

A request handler writes to a logger. A presenter gets the path of a request at run time, and a cache belongs to one request.

<!-- include: Examples/Sources/BasicUsage/Logger.swift -->
<!-- include: Examples/Sources/BasicUsage/RequestHandler.swift -->
<!-- include: Examples/Sources/BasicUsage/RequestPath.swift -->
<!-- include: Examples/Sources/BasicUsage/RequestPresenter.swift -->
<!-- include: Examples/Sources/BasicUsage/RequestScope.swift -->
<!-- include: Examples/Sources/BasicUsage/RequestCache.swift -->

## Resolve from the application

The program shows which objects are shared. It passes a `RequestPath` to an assisted factory, and it creates a scope for the cache.

<!-- include: Examples/Sources/BasicUsage/main.swift -->

To run the program, clone the repository and run `swift run --package-path Examples BasicUsage`.

The program ends here, so it closes nothing. In a long-running app, close each scope when its work ends, and close the application before you drop it.

## Related

[Applications, assisted factories, scopes, and disposal](/docs/skein-swift/api/skein/documentation/skein/applicationsassistedfactoriesscopesanddisposal/) explains [assisted factories](/docs/skein-swift/api/skein/documentation/skein/applicationsassistedfactoriesscopesanddisposal/#Typed-assisted-factories), [scopes](/docs/skein-swift/api/skein/documentation/skein/applicationsassistedfactoriesscopesanddisposal/#Flat-typed-scopes), and [disposal](/docs/skein-swift/api/skein/documentation/skein/applicationsassistedfactoriesscopesanddisposal/#Async-disposal).
