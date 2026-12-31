# Skein for Swift

Skein is a small, type-safe dependency-injection container for Swift. You declare how to create each service and how long it lives, then ask for services by type. APIs without a prefix work on the main actor, with `nonisolated` and custom-global-actor forms for other code.

**[Read the documentation](https://modern-swift-dev.github.io/docs/skein-swift/)** for the guides, when not to use Skein, and the API reference.

## Install

Skein needs Swift 6.4 and macOS 15, iOS 17, tvOS 17, watchOS 10, visionOS 1, or Linux.

```swift title="Package.swift"
dependencies: [
    .package(
        url: "https://github.com/modern-swift-dev/skein-swift",
        from: "1.2.0"
    )
]
```

Then add the `Skein` product to your target, and `SkeinSwiftUI` if SwiftUI views resolve models:

```swift title="Package.swift"
.product(name: "Skein", package: "skein-swift")
```

## Use

```swift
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

The [`Examples`](Examples/README.md) package contains programs that you can run.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md). Skein is available under the [MIT license](LICENSE).
