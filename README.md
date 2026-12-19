# LLMTestHarness-TaskManager

Open `TaskManager.xcodeproj` and run the TaskManager scheme on iOS 26.5 or later. The project uses Swift 6 language mode with complete concurrency checking and requires a Swift 6.2+ compiler for `@concurrent`.

The read-only list loads on appearance and supports pull to refresh. The app stores three sample tasks in a separate SwiftData store named `Tasks` when it opens an empty database.

## How the background fetch works

1. [ContentView](TaskManager/ContentView.swift) owns the observable [TaskListViewModel](TaskManager/TaskListViewModel.swift) in `@State`. SwiftUI calls `load()` from a view-scoped task. The view model publishes its state on `@MainActor`.
2. [TaskStore.open()](TaskManager/TaskStore.swift) uses `@concurrent` to leave the main actor **before** the `@ModelActor` initializer creates its context. This matters with the project's default main-actor isolation and approachable concurrency settings.
3. The store runs a synchronous `FetchDescriptor` query on its own actor. The caller uses `await` to cross that actor boundary. The store maps each [TaskItem](TaskManager/TaskItem.swift) to a [TaskSummary](TaskManager/TaskSummary.swift) containing only its persistent ID, title, and completion flag.

Only immutable, `Sendable` summaries reach SwiftUI. The context and mutable model instances stay in the store. SwiftUI's `@Query` tracks changes through the view's context, so this explicit background fetch needs a reload to reflect later writes.
