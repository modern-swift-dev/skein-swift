---
title: "Use Skein in SwiftUI"
description: "Give views an application, show resolved models, and give a view its own scope."
group: Guides
order: 2
---

# Use Skein in SwiftUI

Use the `SkeinSwiftUI` product when a view needs a model that Skein creates. The view keeps the model for as long as the view has the same identity.

## Add the product

```swift title="Package.swift"
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Skein", package: "skein-swift"),
        .product(name: "SkeinSwiftUI", package: "skein-swift")
    ]
)
```

## Show a model in a view

Create an application, and give it to a view hierarchy with `.skeinApplication(_:)`. A view below it declares the model with `@SkeinState` and `.resolving()`. The global application of `startSkein` is not used.

```swift
import Observation
import Skein
import SkeinSwiftUI
import SwiftUI

@Observable @MainActor final class CounterModel {
    var count = 0
}

let application = try SkeinApplication {
    module {
        factory(CounterModel.self, using: CounterModel.init)
    }
}

struct CounterView: View {
    @SkeinState<CounterModel> private var model: CounterModel?

    init() {
        _model = .resolving()
    }

    var body: some View {
        if let model {
            Button("Count: \(model.count)") { model.count += 1 }
        } else if case let .failure(error)? = $model {
            Text(String(describing: error))
        }
    }
}

struct RootView: View {
    var body: some View {
        CounterView()
            .skeinApplication(application)
    }
}
```

The model is `nil` when resolution failed, and `$model` then holds the error. For a model that conforms to `ObservableObject`, use `@SkeinStateObject` in the same way.

## Give a view its own scope

A scope shares services between a view and the views below it. Register them as `scoped`, add `.skeinScope(_:id:)` to the owning view, and resolve with `.resolving(in:)`.

<!-- separate example -->
```swift
import Observation
import Skein
import SkeinSwiftUI
import SwiftUI

enum DocumentScope: SkeinScope {}

@Observable @MainActor final class EditorModel {
    var text = ""
}

let editing = try SkeinApplication {
    module {
        scoped(DocumentScope.self, EditorModel.self, using: EditorModel.init)
    }
}

struct EditorView: View {
    @SkeinState<EditorModel> private var model: EditorModel?

    init() {
        _model = .resolving(in: DocumentScope.self)
    }

    var body: some View {
        if let model { Text(model.text) }
    }
}

struct DocumentView: View {
    let documentID: String

    var body: some View {
        EditorView()
            .skeinScope(DocumentScope.self, id: documentID)
            .skeinApplication(editing)
            .id(documentID)
    }
}
```

`.id(documentID)` gives the view a new identity for another document, and so a new scope. Without it, the view keeps its first scope.

## Limits

A wrapper resolves main-actor and `nonisolated` bindings. It can't resolve an `actor` binding.

## Related

The [SkeinSwiftUI documentation](/docs/skein-swift/api/skein-swiftui/documentation/skeinswiftui/) has the rules:

- [View-owned scopes](/docs/skein-swift/api/skein-swiftui/documentation/skeinswiftui/#View-owned-scopes): when a scope opens and closes, seeds, and the order of the modifiers.
- [Replacing the application](/docs/skein-swift/api/skein-swiftui/documentation/skeinswiftui/#Replacing-the-application): what to do at sign-out.
- [Retained results and retries](/docs/skein-swift/api/skein-swiftui/documentation/skeinswiftui/#Retained-results-and-retries): why changed arguments are not resolved again.

The page also shows assisted arguments, and `.instance(_:)` for a model that you already have.
