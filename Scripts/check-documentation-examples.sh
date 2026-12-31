#!/usr/bin/env bash
# Compiles the Swift examples of the README, the guides and the site, so they cannot drift from the API.
#
# The examples of a page form one program in Swift 6 mode, as if a reader pasted them into a main.swift
# in order. An example can therefore use what the page showed before it. Two comments change that:
#
#   <!-- separate example -->        The next example starts a new program.
#   <!-- not compiled: <reason> -->  The next example is skipped.
#
# A fence can have a title, as in ```swift title="App.swift". An example titled Package.swift is a part
# of a manifest and is skipped. A Swift fence written in any other way is an error.
#
# Linux has no SwiftUI, so the programs that import it are only compiled on macOS.
set -euo pipefail

cd "$(dirname "$0")/.."
programs="$(mktemp -d)"
trap 'rm -rf "$programs"' EXIT

swift build ${SCRATCH_PATH:+--scratch-path "$SCRATCH_PATH"} >/dev/null
products="$(swift build ${SCRATCH_PATH:+--scratch-path "$SCRATCH_PATH"} --show-bin-path)"

for page in README.md Documentation/Site/index.md $(find Documentation/Site Sources -mindepth 2 -name '*.md'); do
    awk -v page="$page" -v prefix="$programs/$(tr '/' '-' <<< "${page%.md}")" '
        function start() { program = sprintf("%s-%d.swift", prefix, ++count) }
        BEGIN { start() }
        # An example the rules below would miss must not pass unnoticed.
        function fail(message) { printf "%s:%d: error: %s\n", page, NR, message > "/dev/stderr"; failed = 1; exit 1 }
        function fence() { return $0 ~ /^```swift( title="[^"]*")?$/ }
        !inside && tolower($0) ~ /^[ \t>]*([-*+][ \t]+|[0-9]+[.)][ \t]+)?(```+|~~~+)[ \t]*[{.]*swift/ && !fence() {
            fail("write this fence as ```swift or ```swift title=\"…\", without indentation")
        }
        !inside && skip && NF && !fence() { fail("expected the example that is not compiled") }
        /^<!-- separate example -->$/ { start(); next }
        /^<!-- not compiled: .* -->$/ { skip = 1; next }
        !inside && fence() {
            inside = 1
            if (index($0, "title=\"Package.swift\"")) skip = 1
            if (!skip) printf "#sourceLocation(file: \"%s\", line: %d)\n", page, NR + 1 > program
            next
        }
        /^```+[ \t]*$/ && inside { inside = 0; skip = 0; next }
        inside && !skip { print > program }
        END { if (inside && !failed) fail("this example has no closing fence") }
    ' "$page"
done

if [ "$(uname)" = Linux ]; then
    for program in $(grep -l '^import SwiftUI' "$programs"/*.swift); do
        echo "Skipped $(basename "$program"): SwiftUI is not available on Linux."
        rm "$program"
    done
fi

compile() {
    # The build system decides which of the two directories holds the modules.
    options=(-swift-version 6 -I "$1" -I "$1/Modules" -module-name Example -warnings-as-errors)
    if [ "$(uname)" = Darwin ]; then
        xctest="$(xcrun --show-sdk-platform-path)/Developer"
        options+=(-sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macosx15.0")
        options+=(-F "$xctest/Library/Frameworks" -I "$xctest/usr/lib")
    fi
    # Emitting SIL, unlike type checking, also diagnoses data races.
    swiftc "${options[@]}" -emit-sil -o /dev/null "$2"
}
export -f compile

find "$programs" -name '*.swift' -print0 | xargs -0 -n 1 -P 4 bash -c 'compile "$0" "$1"' "$products"
echo "Compiled the examples of $(find "$programs" -name '*.swift' | wc -l | tr -d ' ') programs."
