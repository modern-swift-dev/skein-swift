---
title: "Replace a service in a test"
description: "Run code with a fake service in an application that belongs to one test."
group: Guides
order: 3
---

# Replace a service in a test

A test needs a fake in place of a service that calls a server or a device. Build an application for the test, and register the fake under the same type.

## A production module and a test module

Both modules register a type for `(any GreetingService).self`. `WelcomeMessage` does not know which one it gets.

<!-- include: Examples/Tests/TestingExampleTests/TestingExampleTests.swift -->

Each test creates its own `SkeinApplication`, so the tests share no state. To run them, clone the repository and run `swift test --package-path Examples`.

## Related

- [Testing with manual doubles](/docs/skein-swift/api/skein/documentation/skein/testing/): tests that use the global functions, and fakes that record calls.
- [Test or environment overlays](/docs/skein-swift/api/skein/documentation/skein/modulesandprotocolbindings/#Test-or-environment-overlays): replace some bindings and keep the rest of the production module.
- [Check the graph at startup](/docs/skein-swift/documentation/startup-validation/#check-without-creating-services): find a missing binding in a test.
