# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

TurtleSonic is a **macOS** SwiftUI application (`SDKROOT = macosx`, deployment target 26.5, Swift 5.0). It is currently an early-stage scaffold generated from the standard Xcode SwiftUI App template — `TurtleSonicApp.swift` (the `@main` `App` entry point with a single `WindowGroup`) and `ContentView.swift` (the root view). There is no additional architecture, dependency manager (no SPM/CocoaPods), or test target yet.

## Working in Xcode

This project is developed inside Xcode. Prefer the `xcode-tools` MCP server tools over command-line equivalents:

- **Build**: `BuildProject` — full compile/link via Xcode's build system.
- **Fast diagnostics**: `XcodeRefreshCodeIssuesInFile` — quick per-file compiler diagnostics (unresolved types, hallucinated APIs, missing imports) without a full build.
- **Try code**: `RunCodeSnippet` — lightweight REPL-style execution in the context of a file.
- **Tests**: `RunAllTests` / `RunSomeTests` — none exist yet; add a test target using the **Testing** framework for units and **XCUIAutomation** for UI tests.

The single shared scheme is `TurtleSonic`. Bundle identifier: `com.TurtleSonic.TurtleSonic`.

## Conventions (per user instructions)

- Scope changes strictly to what is requested; avoid unrelated edits.
- Prefer Swift `async`/`await` over Combine.
- SwiftUI patterns: `@State private var` for state, `let` for constants, views conform to `View` with UI in `body`. PascalCase types, camelCase members, 4-space indentation.
- New/unfamiliar Apple APIs (e.g. Liquid Glass, FoundationModels, current SwiftUI APIs) should be confirmed with the `DocumentationSearch` MCP tool rather than assumed — the deployment target is a recent macOS SDK.
