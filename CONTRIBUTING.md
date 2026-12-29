# Contributing

## Documentation

The [central documentation repository](https://github.com/modern-swift-dev/docs) owns Astro, the shared theme, and website/API generation. It builds from `main` daily and on manual runs. Edit page Markdown in `Documentation/Site/` and keep DocC catalogs beside the module sources. See the [docs README](https://github.com/modern-swift-dev/docs/blob/main/README.md) for local build and preview commands. Do not commit generated HTML to this repository.

Run `make check-documentation-examples` after changing a page: it compiles the Swift examples of the README, the guides and the site. Each page is one program, so an example can use what the page showed before it. Put `<!-- separate example -->` above an example that starts over, and `<!-- not compiled: reason -->` above one that is not a program. Run it on macOS after changing the SkeinSwiftUI page: CI runs it on Linux, where SwiftUI is not available.

`make documentation` creates `Skein-Documentation.zip` for GitHub releases.

## Publish a release and site update

The site reads the latest stable GitHub release for its version, date, notes, and installation example. There is no release workflow, so publish a release by hand:

1. On `main`, rename the changelog's "Unreleased" section to the new version and update the version in the README's installation example.
2. Run `make test-all` and `make documentation`.
3. Create and push an annotated semantic-version tag, for example `git tag -a 1.3.0 -m 1.3.0` and `git push origin 1.3.0`.
4. Create the release with the changelog section as its notes and the archive attached: `gh release create 1.3.0 --verify-tag --title 1.3.0 --notes-file <notes> .build/documentation/Skein-Documentation.zip`.

The central documentation workflow picks up the release on its next scheduled or manual run.
