# TaskManager Architecture

TaskManager is a SwiftUI app that lists tasks. Persistence is SwiftData. Queries and writes run off the main actor. The UI talks to that work through `async`/`await`. The design goal is Swift 6 strict concurrency without `@unchecked Sendable`, `nonisolated(unsafe)`, or passing SwiftData model objects across isolation domains.

## Goals

- Keep the main actor free of SwiftData fetch and save work.
- Make every value that crosses an actor boundary `Sendable`.
- Use current macros: `@Model`, `@ModelActor`, `@Observable`.
- Keep the app in MVVM so the view stays declarative and the view model owns presentation state.
- Make the store injectable so view-model tests do not need a real database.

## Layering

```
┌─────────────────────────────────────────────────────────┐
│  @MainActor                                             │
│                                                         │
│  TaskManagerApp                                         │
│       │  owns ModelContainer                            │
│       ▼                                                 │
│  TaskListView  ── @State ──►  TaskListViewModel         │
│       │                         │                       │
│       │                         │  [TaskItem]           │
│       │                         ▼                       │
│       │                   any TaskStoreProtocol         │
└───────┼─────────────────────────┼───────────────────────┘
        │                         │ await
        │                         ▼
        │              ┌──────────────────────────┐
        │              │  TaskStore (@ModelActor) │
        │              │  modelContext            │
        │              │  TaskRecord              │
        │              └────────────┬─────────────┘
        │                           │
        │                           ▼
        │                    ModelContainer
        │                    (Sendable)
        └─────────────────────────────────────────
```

| Layer | Type | Isolation | Responsibility |
| --- | --- | --- | --- |
| App | `TaskManagerApp` | Main actor | Create the `ModelContainer` and root view |
| View | `TaskListView` and child views | Main actor | Render `TaskItem` values and forward user actions |
| View model | `TaskListViewModel` | `@MainActor` | Hold UI state, call the store, publish snapshots |
| Store contract | `TaskStoreProtocol` | `Sendable` | Async API that only exchanges `Sendable` values |
| Persistence actor | `TaskStore` | `@ModelActor` | Fetch, insert, update, delete, save, map to snapshots |
| Persistence model | `TaskRecord` | `nonisolated` `@Model` | SwiftData schema; lives only inside `TaskStore` |
| UI model | `TaskItem` | `nonisolated` value type | Immutable snapshot for the view model and views |

## Concurrency boundary

SwiftData `@Model` classes are reference types bound to a `ModelContext`. A `ModelContext` is not `Sendable`. `PersistentModel` instances are not safe to hop from a background context onto the main actor. The store therefore maps every fetched or mutated `TaskRecord` into a `TaskItem` before returning.

`ModelContainer` is `Sendable`. The app creates one container and passes it into `TaskStore`. `@ModelActor` synthesizes a serial executor and a private `ModelContext` bound to that container. Callers never receive the context or a `TaskRecord`.

```swift
nonisolated protocol TaskStoreProtocol: Sendable {
    func fetchTasks() async throws -> [TaskItem]
    func addTask(title: String) async throws -> TaskItem
    func toggleCompletion(id: UUID) async throws -> TaskItem?
    func deleteTasks(ids: [UUID]) async throws
}
```

Every method on that protocol takes and returns `Sendable` values: `String`, `UUID`, `TaskItem`, and arrays of those. The view model can `await` the store from the main actor, and the compiler can prove the hop is safe.

## Build settings that shape the code

The app target is compiled with:

- `SWIFT_VERSION = 6.0`
- `SWIFT_STRICT_CONCURRENCY = complete`
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
- `SWIFT_APPROACHABLE_CONCURRENCY = YES`

Default Main Actor isolation means unmarked types are isolated to the main actor. That is convenient for views and the view model, and it is a problem for types that must run on `TaskStore`. Those types are marked `nonisolated` so the model actor can use them without hopping back to the main actor.

The test targets use Swift 6 as well. They do not set default Main Actor isolation, so the test suites that touch `TaskListViewModel` are marked `@MainActor` explicitly.

## Persistence model: `TaskRecord`

```swift
@Model
nonisolated final class TaskRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var isCompleted: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        isCompleted: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.createdAt = createdAt
    }
}
```

### Why a separate persistence type

`TaskRecord` is the SwiftData schema. It is a class, it is observable, and it is tied to the context that fetched it. The rest of the app never sees it. That keeps the UI independent of SwiftData observation and keeps `@Model` objects off the main actor after a background fetch.

### Why `nonisolated`

With default Main Actor isolation, an unmarked `@Model` class would be main-actor isolated. `TaskStore` runs on its own actor. Marking `TaskRecord` `nonisolated` lets the model actor read and write its properties on the store's executor.

`@Model` appears before `nonisolated` because that attribute order is what the compiler accepts for this macro.

### Why `UUID` identity

`UUID` is `Sendable`, stable, and independent of SwiftData's temporary-then-permanent identifier lifecycle. The UI, the view model, and the store all refer to a task by the same value. `@Attribute(.unique)` keeps that identity unique in the store.

`PersistentIdentifier` is also `Sendable` and is SwiftData's native identity. This app uses `UUID` so the UI model does not import SwiftData and so tests can construct identities without a container.

### Why the type is not named `Task`

`Task` is the Swift concurrency type. Naming the model `Task` would collide with `Task { ... }` and `Task.isCancelled` at call sites. `TaskRecord` is the stored row; `TaskItem` is the snapshot shown in the UI.

## UI model: `TaskItem`

```swift
nonisolated struct TaskItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let isCompleted: Bool
    let createdAt: Date
}
```

`TaskItem` is the only task representation the view model and views hold.

- It is a struct, so copies are independent of any `ModelContext`.
- Every stored property is `Sendable`, so the struct is `Sendable`.
- Properties are `let`, so a snapshot cannot drift from the fetch that produced it. A later mutation produces a new snapshot on the next fetch.
- `Identifiable` gives `ForEach` a stable identity.
- `Hashable` and `Equatable` let `@Observable` skip invalidation when a rewritten array is equal to the previous one.
- `nonisolated` keeps the type usable from both `TaskStore` and the main actor under default Main Actor isolation.

Mapping happens on the store, after the fetch, while the `TaskRecord` is still isolated to `TaskStore`:

```swift
private func snapshot(from record: TaskRecord) -> TaskItem {
    TaskItem(
        id: record.id,
        title: record.title,
        isCompleted: record.isCompleted,
        createdAt: record.createdAt
    )
}
```

`TaskItem` does not import SwiftData. The UI layer depends on values, not on the persistence framework.

## Background store: `TaskStore`

```swift
@ModelActor
actor TaskStore: TaskStoreProtocol {
    func fetchTasks() async throws -> [TaskItem] {
        // `SortDescriptor` needs a `Comparable` key, so sort by date in the fetch
        // and keep incomplete tasks first in memory on this actor.
        let descriptor = FetchDescriptor<TaskRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let records = try modelContext.fetch(descriptor)
        return records
            .map(snapshot(from:))
            .sorted { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted {
                    return !lhs.isCompleted
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    func addTask(title: String) async throws -> TaskItem {
        let record = TaskRecord(title: title)
        modelContext.insert(record)
        try modelContext.save()
        return snapshot(from: record)
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let record = try fetchRecord(id: id) else { return nil }
        record.isCompleted.toggle()
        try modelContext.save()
        return snapshot(from: record)
    }

    func deleteTasks(ids: [UUID]) async throws {
        for id in ids {
            if let record = try fetchRecord(id: id) {
                modelContext.delete(record)
            }
        }
        try modelContext.save()
    }

    private func fetchRecord(id: UUID) throws -> TaskRecord? {
        var descriptor = FetchDescriptor<TaskRecord>(
            predicate: #Predicate<TaskRecord> { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }
}
```

### Why `@ModelActor`

`@Query` and `ModelContainer.mainContext` run on the main actor. This app is required to query in the background, so the fetch cannot live in the view. `@ModelActor` is SwiftData's supported way to give an actor its own `ModelContext` and serial executor. All reads and writes for that context happen on one executor, which matches SwiftData's thread-confinement rules.

A hand-rolled `actor` that created its own `ModelContext` would have to reproduce the executor wiring that `@ModelActor` already generates.

### Why the protocol is `Sendable` and `nonisolated`

`TaskListViewModel` stores `any TaskStoreProtocol`. That existential crosses into the main-actor view model and is called with `await`. The protocol is `Sendable` so the stored reference is safe. It is `nonisolated` so the protocol itself is not main-actor isolated under the module default.

`TaskStore` is an actor, so it is already `Sendable`. `InMemoryTaskStore` in the test target is also an actor for the same reason.

### Why predicates are built inside the actor

`#Predicate` and `FetchDescriptor` are constructed in `TaskStore` methods. The view model passes `UUID` values, which are `Sendable`. Building the descriptor on the actor avoids sending query objects across isolation and keeps SwiftData types next to the context that uses them.

### Why writes call `save()`

SwiftUI's main-actor context autosaves. A context created for a model actor does not get that behavior. Each mutating method calls `try modelContext.save()` so the next fetch, including a fetch after process relaunch, sees the write.

### Why fetch sorts in two steps

`SortDescriptor` requires a `Comparable` key path. `Date` qualifies, so the fetch sorts newest first. `Bool` does not, so incomplete-first ordering is applied in memory after mapping to `TaskItem`. That work stays on the model actor, and the view model receives an already ordered array.

### Why lookup uses the app `UUID`

Mutations take `UUID`, fetch the matching `TaskRecord` with a predicate and `fetchLimit = 1`, then mutate that record on the store's context. The UI never needs a live model object to toggle or delete a row.

## View model: `TaskListViewModel`

```swift
@MainActor
@Observable
final class TaskListViewModel {
    private(set) var tasks: [TaskItem] = []
    private(set) var isLoading = false
    var newTaskTitle = ""
    var errorMessage: String?

    var isErrorPresented: Bool {
        get { errorMessage != nil }
        set {
            if !newValue {
                errorMessage = nil
            }
        }
    }

    var canAddTask: Bool {
        !newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ObservationIgnored
    private let store: any TaskStoreProtocol

    init(store: any TaskStoreProtocol) {
        self.store = store
    }

    convenience init(modelContainer: ModelContainer) {
        self.init(store: TaskStore(modelContainer: modelContainer))
    }

    func loadTasks() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let fetched = try await store.fetchTasks()
            guard !Task.isCancelled else { return }
            tasks = fetched
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addTask() async {
        let title = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        newTaskTitle = ""

        do {
            _ = try await store.addTask(title: title)
            tasks = try await store.fetchTasks()
        } catch {
            if newTaskTitle.isEmpty {
                newTaskTitle = title
            }
            errorMessage = error.localizedDescription
        }
    }

    func toggleCompletion(for task: TaskItem) async {
        do {
            _ = try await store.toggleCompletion(id: task.id)
            tasks = try await store.fetchTasks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTasks(at offsets: IndexSet) async {
        let ids = offsets.map { tasks[$0].id }
        guard !ids.isEmpty else { return }

        do {
            try await store.deleteTasks(ids: ids)
            tasks = try await store.fetchTasks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
```

### Why MVVM with `@Observable`

The view renders state and forwards events. The view model owns the task array, loading flag, draft title, and error text. `@Observable` gives per-property tracking, so a view that reads `tasks` is not invalidated by an unrelated `newTaskTitle` edit unless it also reads that property.

`@MainActor` matches how SwiftUI reads the model during `body`. Background store results are assigned only after `await`, back on the main actor.

`ObservableObject` and `@Published` are unused. `@Observable` is the current observation model for this deployment target.

### Why two initializers

`init(store:)` is the dependency-injection entry. Tests pass `InMemoryTaskStore`. `init(modelContainer:)` is the app entry: it constructs `TaskStore` with the shared container. Creating the store on the main actor is valid. `@ModelActor` still runs later method bodies on its serial executor. The container is `Sendable`, so handing it to the store does not require an unsafe transfer.

### Why the store is `@ObservationIgnored`

The store is a dependency, not display state. Observation should track `tasks`, `isLoading`, `newTaskTitle`, and `errorMessage`. Ignoring the store keeps view updates tied to those properties.

### Why mutations refetch

After add, toggle, or delete, the view model asks the store for a fresh `[TaskItem]`. The list order depends on completion and creation date, and the store is the source of that order. Refetching keeps the published array identical to the persisted result, including the incomplete-first sort.

The store methods also return the mutated snapshot. The view model currently uses the refetch for the published list and treats the returned snapshot as confirmation that the write completed.

### Why delete copies IDs before `await`

```swift
let ids = offsets.map { tasks[$0].id }
```

`IndexSet` refers to the current `tasks` array. Copying the IDs on the main actor, before the first suspension, means a later change to `tasks` cannot make those offsets point at the wrong rows.

### Why add clears the draft immediately

The title is trimmed, the field is cleared, and then the store write is awaited. The UI feels immediate. If the write fails and the field is still empty, the draft is restored so the user does not lose the text.

### Why cancellation is ignored as an error

`.task` cancels when the view disappears. `loadTasks()` returns without setting `errorMessage` when the fetch throws `CancellationError` or when `Task.isCancelled` is true after the fetch. A cancelled load is expected lifecycle, not a user-facing failure.

### Why `isErrorPresented` exists

The alert needs a `Bool` binding. `isErrorPresented` derives that from `errorMessage` and clears the message when the alert is dismissed. The view can bind `$viewModel.isErrorPresented` instead of building a closure binding.

## Views

```swift
struct TaskListView: View {
    @State private var viewModel: TaskListViewModel

    init(modelContainer: ModelContainer) {
        _viewModel = State(initialValue: TaskListViewModel(modelContainer: modelContainer))
    }

    init(viewModel: TaskListViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        NavigationStack {
            List {
                AddTaskBar(
                    title: $viewModel.newTaskTitle,
                    canAddTask: viewModel.canAddTask,
                    onAdd: { Task { await viewModel.addTask() } }
                )
                TaskListContent(
                    tasks: viewModel.tasks,
                    isLoading: viewModel.isLoading,
                    onToggle: { task in
                        Task { await viewModel.toggleCompletion(for: task) }
                    },
                    onDelete: { offsets in
                        Task { await viewModel.deleteTasks(at: offsets) }
                    }
                )
            }
            .navigationTitle("Tasks")
            .refreshable {
                await viewModel.loadTasks()
            }
            .task {
                await viewModel.loadTasks()
            }
            .alert(
                "Something Went Wrong",
                isPresented: $viewModel.isErrorPresented
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }
}
```

### Why the view owns the view model with `@State`

`TaskListView` creates the view model once and keeps it for the view's lifetime. `@State` is the ownership tool for an `@Observable` model created by the view. `@StateObject` is the older `ObservableObject` path.

The second initializer accepts an existing view model so previews and tests can inject one.

### Why `@Bindable` is local to `body`

`newTaskTitle` and `isErrorPresented` need two-way bindings. `@Bindable` produces those bindings from the `@Observable` model. Read-only values such as `tasks` and `isLoading` are passed into child views as plain inputs.

### Why child views are separate types

`AddTaskBar`, `TaskListContent`, and `TaskRowView` are separate `View` structs with narrow inputs.

- `AddTaskBar` owns the text field, add button, and focus.
- `TaskListContent` chooses among loading, empty, and populated list.
- `TaskRowView` receives one `TaskItem` and a toggle closure.

A row that receives the whole view model would re-render whenever any view-model property changed. Passing the snapshot keeps each row dependent on the value it displays. The list view still reads `viewModel.tasks`, which is correct: the list shape depends on that array.

`TaskRowView` is a single `Button` containing an `HStack`, so each `List` row has one top-level view. That preserves `List`'s identity fast path.

### Why `.task` and `.refreshable`

`.task` starts `loadTasks()` when the view appears and cancels it when the view disappears. `.refreshable` uses the same async load for pull-to-refresh. Button actions wrap the view-model calls in `Task { await ... }` because those actions are synchronous closures that start unstructured work owned by the view model.

### Why the row uses `.buttonStyle(.borderless)`

A task row is a button inside a `List`. `.borderless` keeps the row tappable as a list button. The row exposes an accessibility label of the task title and a value of `"Completed"` or `"Not completed"`. The checkmark image is hidden from accessibility because the button value already conveys completion.

### Why `AddTaskBar` clears focus after add

```swift
@FocusState private var isTitleFocused: Bool

private func addTask() {
    onAdd()
    isTitleFocused = false
}
```

After a successful add, the keyboard should leave the field so the new row can be tapped. Focus is view-local state, so it lives on `AddTaskBar` rather than on the view model.

### Why dates use a format style

```swift
Text(task.createdAt, format: .dateTime.month().day().hour().minute())
```

`Text`'s format parameter follows the user's locale. The view does not build a `DateFormatter`.

## App entry

```swift
@main
struct TaskManagerApp: App {
    private let modelContainer: ModelContainer

    init() {
        do {
            let isUITesting = ProcessInfo.processInfo.arguments.contains("-ui-testing")
            let configuration = ModelConfiguration(isStoredInMemoryOnly: isUITesting)
            modelContainer = try ModelContainer(for: TaskRecord.self, configurations: configuration)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TaskListView(modelContainer: modelContainer)
        }
    }
}
```

The app owns one `ModelContainer` for `TaskRecord`. The root view receives that container and builds the view model from it.

`.modelContainer` and `@Query` are unused. Those APIs bind SwiftData to the main-actor environment context. This app's reads and writes go through `TaskStore`, so the environment context is not part of the data path.

UI tests launch with `-ui-testing`. That switches the container to an in-memory store so each launch starts empty and does not depend on leftover simulator data. Normal launches persist to disk.

Container creation failure is treated as unrecoverable at launch. The app cannot list or save tasks without a store.

## Data flow

### Load

1. `TaskListView` appears and `.task` calls `viewModel.loadTasks()`.
2. The view model sets `isLoading` and awaits `store.fetchTasks()`.
3. `TaskStore` fetches `TaskRecord` values on its executor, maps them to `[TaskItem]`, and sorts them.
4. The view model assigns `tasks` on the main actor.
5. SwiftUI re-renders the list from those snapshots.

### Add

1. The user types a title. `AddTaskBar` binds to `viewModel.newTaskTitle`.
2. Add or submit calls `viewModel.addTask()`.
3. The view model trims the title, clears the field, and awaits `store.addTask(title:)`.
4. `TaskStore` inserts a `TaskRecord`, saves, and returns a `TaskItem`.
5. The view model refetches and replaces `tasks`.

### Toggle and delete

Toggle sends the row's `UUID` to `toggleCompletion(id:)`. Delete copies the selected IDs, then calls `deleteTasks(ids:)`. Both paths save on the store and refetch before the list updates.

## Testing strategy

Three layers match the architecture.

**Store tests** create an in-memory `ModelContainer`, construct `TaskStore`, and assert fetch order, toggle, and delete. These tests exercise the real SwiftData path on the model actor.

**View-model tests** inject `InMemoryTaskStore`, an actor that stores `[TaskItem]` in memory. They assert that `loadTasks()` publishes store results and that `addTask()` trims the draft, clears the field, and reloads. The view model is tested without SwiftData.

**UI tests** launch with `-ui-testing`, add a task, toggle it, and delete it. The toggle assertion waits for the accessibility value to become `"Completed"` because the store write and refetch are asynchronous.

```swift
actor InMemoryTaskStore: TaskStoreProtocol {
    private var tasks: [TaskItem]
    // fetch, add, toggle, and delete operate on `tasks`
}
```

`InMemoryTaskStore` is an actor so it satisfies `TaskStoreProtocol: Sendable` the same way `TaskStore` does.

## Decisions that were deliberately avoided

| Choice | Reason |
| --- | --- |
| `@Query` in the view | `@Query` fetches on the main actor. The requirement is a background query. |
| Returning `[TaskRecord]` from the store | `@Model` instances belong to the store's context and are not a safe UI model. |
| `@unchecked Sendable` on `TaskRecord` or `ModelContext` | That would silence the compiler without restoring isolation. |
| `nonisolated(unsafe)` | The design does not need an unchecked escape hatch. |
| `DispatchQueue` or completion handlers | The store API is `async`, and callers use `await`. |
| Naming the model `Task` | It collides with Swift concurrency's `Task`. |
| Sorting `isCompleted` in `SortDescriptor` | `Bool` is not `Comparable`, so that sort is applied after the fetch. |
| Optimistic local mutation of `tasks` | A refetch keeps order and persisted state aligned after each write. |

## File map

| File | Role |
| --- | --- |
| `TaskManager/TaskManagerApp.swift` | Container lifetime and root view |
| `TaskManager/TaskRecord.swift` | SwiftData model |
| `TaskManager/TaskItem.swift` | Sendable snapshot |
| `TaskManager/TaskStore.swift` | Protocol and `@ModelActor` implementation |
| `TaskManager/TaskListViewModel.swift` | Main-actor presentation state |
| `TaskManager/TaskListView.swift` | List UI, row, add bar, preview |
| `TaskManagerTests/TaskManagerTests.swift` | Store and view-model tests |
| `TaskManagerUITests/TaskManagerUITests.swift` | Add, toggle, and delete flow |

## Trade-offs

The list is a snapshot, not a live SwiftData query. External changes, such as a future second writer, would not appear until the next load, refresh, or mutation refetch. For a single-writer task list, refetch-after-write is enough and keeps the concurrency boundary simple.

Each mutation does a write and a full refetch. That is acceptable for a small task list. A larger store could return the updated snapshot and patch the in-memory array, at the cost of duplicating sort rules in the view model.

`TaskStore` is created when the view model is created. The first `await` is what moves work onto the model actor. Container setup stays on the main actor at launch, which is the same place the app already creates `ModelContainer`.
