# TaskManager

A minimal SwiftUI task list built as a showcase for **Swift 6 strict
concurrency** with SwiftData, MVVM, `@Observable`, `@Model`, and
`@ModelActor`.

## Architecture

| Layer | Type | Isolation / role |
|---|---|---|
| Model | `TaskItem` (`@Model`) | Persisted only. Non-`Sendable`; never leaves the repository. Named `TaskItem`, not `Task`, so it can't shadow Swift's async `Task { }`. |
| DTO | `TaskSnapshot` | `Sendable` struct — the *only* representation of a task that crosses an actor boundary. |
| Repository | `TaskRepository` (`@ModelActor`) | Owns the isolated `modelContext`. All fetch/insert/mutate/save work runs off the main actor, via `async throws` methods taking plain inputs and returning snapshots. |
| View model | `TaskListViewModel` (`@MainActor` + `@Observable`) | UI-facing state only. `await`s the repository and patches its `[TaskSnapshot]` array from returned values; captures `Sendable` ids before any suspension point. No SwiftData imports. |
| View | `ContentView` | No `@Query`, no `modelContext`. Owns the view model in `@State`, loads with `.task`, mutates with `Task { await … }`. |

The project is set to `SWIFT_VERSION = 6.0`,
`SWIFT_STRICT_CONCURRENCY = complete`, and has **no** default
`@MainActor` isolation — isolation is declared explicitly, only on the
view model.

## Run / test

```sh
xcodebuild build-for-testing -project TaskManager.xcodeproj -scheme TaskManager \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

xcodebuild test -project TaskManager.xcodeproj -scheme TaskManager \
  -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:TaskManagerTests
```

> **First run after switching from the SwiftData template:** if a
> simulator still has the old `Item`-model store, `ModelContainer`
> creation fails (schema migration error) and the app fatal-errors.
> Delete the app / erase the simulator once — there is no user data to
> preserve in the template store. The unit tests use in-memory stores
> and are unaffected.
