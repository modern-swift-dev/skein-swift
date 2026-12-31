# ``Skein``

Skein is a small, type-safe dependency-injection container for Swift.

## Overview

Skein supports independently owned applications as well as a global convenience API. Its default API is MainActor-isolated, with explicit Sendable nonisolated and custom-global-actor alternatives.

[Getting started](https://modern-swift-dev.github.io/docs/skein-swift/documentation/getting-started/) shows how to add the package, declare a first module, and resolve a service.

The examples in these articles are written as in `main.swift`. In any other file, a global or static module needs `@MainActor`, as in `@MainActor let appModule = module { ... }`, unless your target uses MainActor as its default isolation.

## Topics

### Essentials

- <doc:BindingsAndLifetimes>
- <doc:ModulesAndProtocolBindings>
- <doc:Qualifiers>

### Application composition

- <doc:ApplicationsAssistedFactoriesScopesAndDisposal>
- <doc:LifecycleAndErrors>
- <doc:ConcurrencyAndLimitations>

### Development

- <doc:Testing>
- <doc:MigrationMainActorValidation>
