# TaskManager Architecture

This document describes the architecture, concurrency model, implementation details, and design rationale for **TaskManager** — a SwiftUI + SwiftData app built under **Swift 6 strict concurrency** (`SWIFT_VERSION = 6.0`) using MVVM and modern Swift macros (`@Model`, `@ModelActor`, `@Observable`).

---

## 1. Architectural Goals

1. **Zero Main-Thread Persistence Work**: Execute all SwiftData `FetchDescriptor` queries, sorting, inserts, updates, and deletes on a dedicated background serial executor (`@ModelActor`).
2. **Strict Swift 6 Concurrency Without "Sendability Hell"**: Compile cleanly with `SWIFT_VERSION = 6.0` and `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` — with **no** `@unchecked Sendable`, **no** `nonisolated(unsafe)`, and **no** actor-isolation workarounds.
3. **Dual Isolation-Mode Compatibility**: Compile cleanly under both standard Swift 6 (`nonisolated` default) and Xcode's Approachable Concurrency (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).
4. **Clean MVVM Separation & Testability**: Keep SwiftUI views free of SwiftData queries (`@Query` / `@Environment(\.modelContext)`), isolate UI state on `@MainActor`, and abstract persistence behind a `Sendable` protocol for deterministic unit testing with Swift Testing.

---

## 2. High-Level Architecture & Concurrency Boundaries

The codebase is split into three strict isolation zones separated by a **Sendable Value-Type Boundary**:

```
┌──────────────────────────────────────────────────────────────────────┐
│  @MainActor (UI & Presentation Layer)                                │
│                                                                      │
│   TaskManagerApp  ──(ModelContainer: Sendable)──▶  TaskListView      │
│                                                         │            │
│                                                    @State owns       │
│                                                         ▼            │
│                                                 TaskListViewModel    │
│                                             (@MainActor @Observable) │
└─────────────────────────────────────────────────────────┬────────────┘
                                                          │
          ═══════════════ Sendable Boundary ══════════════╪═══════════
           Crosses ONLY immutable value types & primitives│
           • In:  String, UUID, [UUID]                    │ async/await
           • Out: TaskItem, [TaskItem] (Sendable structs) │
          ════════════════════════════════════════════════╪═══════════
                                                          ▼
┌──────────────────────────────────────────────────────────────────────┐
│  Background Serial Executor (Persistence Layer)                      │
│                                                                      │
│                    TaskStoreProtocol: Sendable                       │
│                               ▲                                      │
│                               │ conforms                             │
│                      @ModelActor actor TaskStore                     │
│                       • owns private ModelContext                    │
│                       • queries & mutates TaskRecord (@Model)        │
│                       • maps TaskRecord ──▶ TaskItem BEFORE return   │
│                               │                                      │
│                               ▼                                      │
│                         ModelContainer                               │
└──────────────────────────────────────────────────────────────────────┘
```

### Project File Layout

| File | Layer | Isolation | Responsibility |
| --- | --- | --- | --- |
| `TaskManager/TaskRecord.swift` | Persistence Model | `nonisolated` (`@Model`) | SwiftData schema entity; never leaves `TaskStore` |
| `TaskManager/TaskItem.swift` | Domain / DTO | `nonisolated` (`Sendable` struct) | Immutable value snapshot crossing actor boundaries |
| `TaskManager/TaskStore.swift` | Data Access | `@ModelActor` (background serial actor) | Executes SwiftData queries, sorting, mutations, and explicit saves |
| `TaskManager/TaskListViewModel.swift` | Presentation (VM) | `@MainActor` (`@Observable`) | Holds observable UI state and coordinates async store operations |
| `TaskManager/TaskListView.swift` | UI (View) | `@MainActor` (SwiftUI `View`) | Declarative UI, `.task(id:)` lifecycle, search, swipe actions, alerts |
| `TaskManager/TaskManagerApp.swift` | Composition Root | `@MainActor` (`App`) | Creates `ModelContainer` and injects it into `TaskListView` |
| `TaskManagerTests/TaskManagerTests.swift` | Tests | Swift Testing (`@Suite`, `@Test`) | Persistence tests, isolated VM tests (`MockTaskStore`), and end-to-end tests |

---

## 3. Layer-by-Layer Implementation

### 3.1 Persistence Model (`TaskManager/TaskRecord.swift`)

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

### 3.2 Sendable Value-Type DTO (`TaskManager/TaskItem.swift`)

```swift
nonisolated struct TaskItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let isCompleted: Bool
    let createdAt: Date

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

    init(record: TaskRecord) {
        self.id = record.id
        self.title = record.title
        self.isCompleted = record.isCompleted
        self.createdAt = record.createdAt
    }
}
```

### 3.3 Background SwiftData Actor (`TaskManager/TaskStore.swift`)

```swift
nonisolated protocol TaskStoreProtocol: Sendable {
    func fetchTasks(matching searchText: String) async throws -> [TaskItem]
    func addTask(title: String) async throws -> TaskItem
    func toggleCompletion(id: UUID) async throws -> TaskItem?
    func deleteTasks(ids: [UUID]) async throws
}

@ModelActor
actor TaskStore: TaskStoreProtocol {

    func fetchTasks(matching searchText: String = "") async throws -> [TaskItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        var predicate: Predicate<TaskRecord>?
        if !trimmed.isEmpty {
            predicate = #Predicate<TaskRecord> { record in
                record.title.localizedStandardContains(trimmed)
            }
        }

        let descriptor = FetchDescriptor<TaskRecord>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )

        let records = try modelContext.fetch(descriptor)

        // Convert to Sendable `TaskItem` and sort incomplete-first on this background actor.
        return records
            .map(TaskItem.init(record:))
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
        return TaskItem(record: record)
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let record = try fetchRecord(id: id) else { return nil }
        record.isCompleted.toggle()
        try modelContext.save()
        return TaskItem(record: record)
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

### 3.4 ViewModel (`TaskManager/TaskListViewModel.swift`)

```swift
@MainActor
@Observable
final class TaskListViewModel {
    private(set) var tasks: [TaskItem] = []
    private(set) var isLoading = false
    var newTaskTitle = ""
    var searchText = ""
    var errorMessage: String?

    /// Instantiating `TaskStore` in `Task.detached` guarantees its
    /// `DefaultSerialModelExecutor` is created off the main thread.
    @ObservationIgnored
    private let storeTask: Task<any TaskStoreProtocol, Never>

    init(modelContainer: ModelContainer) {
        self.storeTask = Task.detached(priority: .userInitiated) {
            TaskStore(modelContainer: modelContainer)
        }
    }

    /// Dependency injection initializer for unit tests and lightweight previews.
    init(store: any TaskStoreProtocol) {
        self.storeTask = Task { store }
    }

    func loadTasks() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let store = await storeTask.value
            let fetched = try await store.fetchTasks(matching: searchText)
            guard !Task.isCancelled else { return }
            tasks = fetched
        } catch is CancellationError {
            // Expected when SwiftUI cancels `.task(id:)` during rapid typing.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addTask() async {
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        newTaskTitle = ""

        do {
            let store = await storeTask.value
            _ = try await store.addTask(title: trimmed)
            tasks = try await store.fetchTasks(matching: searchText)
        } catch {
            if newTaskTitle.isEmpty { newTaskTitle = trimmed }
            errorMessage = error.localizedDescription
        }
    }

    func toggleCompletion(for task: TaskItem) async {
        do {
            let store = await storeTask.value
            _ = try await store.toggleCompletion(id: task.id)
            tasks = try await store.fetchTasks(matching: searchText)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTasks(at offsets: IndexSet) async {
        // Capture IDs synchronously on @MainActor before suspending.
        let idsToDelete = offsets.map { tasks[$0].id }
        guard !idsToDelete.isEmpty else { return }

        do {
            let store = await storeTask.value
            try await store.deleteTasks(ids: idsToDelete)
            tasks = try await store.fetchTasks(matching: searchText)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
```

### 3.5 SwiftUI View & App Entry Point (`TaskListView.swift` & `TaskManagerApp.swift`)

```swift
@main
struct TaskManagerApp: App {
    private let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try ModelContainer(for: TaskRecord.self)
        } catch {
            fatalError("Failed to initialize ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TaskListView(modelContainer: modelContainer)
        }
    }
}
```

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
        NavigationStack {
            List {
                addTaskSection
                tasksSection
            }
            .navigationTitle("Tasks")
            .searchable(text: $viewModel.searchText, prompt: "Search tasks")
            .refreshable {
                await viewModel.loadTasks()
            }
            .task(id: viewModel.searchText) {
                await viewModel.loadTasks()
            }
            .alert(
                "Something Went Wrong",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }
    // ...
}
```

---

## 4. Rationale for Architectural Decisions

### 4.1 Encapsulating `@Model` Behind a `Sendable` DTO (`TaskItem`)

**Decision**: Keep `TaskRecord` (`@Model`) strictly private to `TaskStore` and return immutable `TaskItem` structs across actor boundaries.

**Rationale**:
- SwiftData `@Model` classes are mutable reference types bound to the `ModelContext` that fetched them. They intentionally do **not** conform to `Sendable`.
- Attempting to return `[TaskRecord]` from a `@ModelActor` to a `@MainActor` ViewModel triggers Swift 6 strict concurrency errors — the primary source of "sendability hell" in SwiftData apps.
- Suppressing those errors with `@unchecked Sendable` or `nonisolated(unsafe)` is genuinely unsafe: reading a `@Model`'s properties on the main thread while its owning `ModelContext` executes on a background queue causes data races and crashes.
- Mapping `[TaskRecord]` to `[TaskItem]` **inside** `TaskStore` guarantees that all SwiftData property reads happen on the actor's serial executor, and only immutable, compiler-verified `Sendable` value types cross into `@MainActor`.

### 4.2 Using `@Attribute(.unique) var id: UUID` Instead of `PersistentIdentifier`

**Decision**: Identify tasks across layers with an explicit `UUID` rather than SwiftData's `PersistentIdentifier`.

**Rationale**:
- Although `PersistentIdentifier` is `Sendable`, an unsaved inserted `@Model` starts with a temporary `PersistentIdentifier` that changes once `modelContext.save()` runs, creating subtle identity bugs if captured too early.
- Calling `modelContext.model(for: persistentID)` on a deleted or missing identifier can fault/trap at runtime, whereas `FetchDescriptor` with `#Predicate<TaskRecord> { $0.id == id }` and `fetchLimit = 1` safely returns `nil`.
- `TaskItem` with a `UUID` has **zero** SwiftData dependency, making it trivial to construct in unit tests, SwiftUI `#Preview`s, and `MockTaskStore` without spinning up a `ModelContainer`.

### 4.3 Explicit `nonisolated` on `TaskRecord`, `TaskItem`, and `TaskStoreProtocol`

**Decision**: Annotate `TaskRecord` (`@Model nonisolated final class`), `TaskItem` (`nonisolated struct`), and `TaskStoreProtocol` (`nonisolated protocol`) explicitly as `nonisolated`.

**Rationale**:
- The Xcode project configures `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and `SWIFT_APPROACHABLE_CONCURRENCY = YES` alongside `SWIFT_VERSION = 6.0`.
- Under `MainActor` default isolation, unannotated classes, structs, and protocols are implicitly `@MainActor`-isolated. If `TaskRecord` or `TaskItem` were implicitly `@MainActor`, accessing `record.title` or calling `TaskItem(record:)` inside `@ModelActor actor TaskStore` would fail to compile under Swift 6 strict concurrency.
- Explicitly marking these persistence and transfer types `nonisolated` makes the code compile identically with zero warnings whether `SWIFT_DEFAULT_ACTOR_ISOLATION` is `MainActor` or `nonisolated`.
- Note on Swift grammar: attached macros like `@Model` must precede declaration modifiers (`nonisolated`), hence `@Model nonisolated final class TaskRecord`.

### 4.4 Creating `TaskStore` via `Task.detached` Stored as `Task<any TaskStoreProtocol, Never>`

**Decision**: Hold `@ObservationIgnored private let storeTask: Task<any TaskStoreProtocol, Never>` inside `TaskListViewModel`, initialized via `Task.detached { TaskStore(modelContainer: modelContainer) }`.

**Rationale**:
- `@ModelActor`'s synthesized `init(modelContainer:)` creates a `ModelContext` and wraps it in `DefaultSerialModelExecutor`. If instantiated directly on `@MainActor`, the underlying serial queue can inherit the caller's thread (the main thread) on some iOS versions, defeating background execution.
- Spawning `TaskStore(modelContainer:)` inside `Task.detached(priority: .userInitiated)` guarantees the `ModelContext` and `DefaultSerialModelExecutor` are created on a background thread.
- Storing the creation handle as a non-throwing `Task` avoids making `store` an optional (`TaskStore?`) or requiring an `async init` on the ViewModel, which SwiftUI's `@State` cannot call directly. After initialization completes (microseconds), every subsequent `await storeTask.value` immediately resolves to the same cached `TaskStore` instance.
- Marking `storeTask` with `@ObservationIgnored` prevents `@Observable` from generating unnecessary observation tracking for a constant internal dependency.
- Providing a second `init(store: any TaskStoreProtocol)` initializer preserves clean synchronous dependency injection for tests and previews.

### 4.5 Sorting by `createdAt` in `FetchDescriptor` and Partitioning `isCompleted` on the Background Actor

**Decision**: Sort by `SortDescriptor(\.createdAt, order: .reverse)` in SwiftData, then partition incomplete tasks ahead of completed tasks inside `TaskStore.fetchTasks(matching:)`.

**Rationale**:
- Swift's `Bool` does not conform to `Comparable`. In SwiftData, `SortDescriptor(\.isCompleted)` resolves to an overload constrained to `Compared: NSObject`, which fails to compile for pure-Swift `@Model` classes.
- Keeping the secondary sort inside `TaskStore` (after mapping to `[TaskItem]`) ensures sorting still executes off the main thread while maintaining a deterministic order (incomplete first, newest first within each group).

### 4.6 Explicit `try modelContext.save()` After Every Mutation

**Decision**: Call `try modelContext.save()` explicitly inside `addTask`, `toggleCompletion`, and `deleteTasks`.

**Rationale**:
- Unlike SwiftUI's main-actor `modelContainer.mainContext`, background `ModelContext` instances created by `@ModelActor` have `autosaveEnabled = false` by default. Without explicit `save()` calls, mutations remain in memory and are lost when the actor or app terminates.

### 4.7 Avoiding `@Query` and `@Environment(\.modelContext)` in Views

**Decision**: Do not use `@Query` or `@Environment(\.modelContext)` in `TaskListView`; instead, inject `ModelContainer` at the composition root and drive UI updates from `TaskListViewModel`.

**Rationale**:
- `@Query` executes fetches on `@MainActor` and couples SwiftUI views directly to SwiftData's `@Model` types, breaking MVVM boundaries and making unit testing impossible without SwiftUI view hosting.
- `ModelContainer` itself **is** `Sendable`, making it the ideal object to construct once in `TaskManagerApp` and pass downward to create background actors safely.

### 4.8 Structured Concurrency, Cancellation, and Safe UI State Transitions

**Decision**: Drive loading via `.task(id: viewModel.searchText)`, handle cancellation explicitly, capture indices before `await`, and restore failed form input.

**Rationale**:
- **`.task(id: viewModel.searchText)`**: SwiftUI automatically cancels the previous in-flight `loadTasks()` task whenever the user types a new character and cancels on view disappearance.
- **Cancellation safety**: `loadTasks()` checks `guard !Task.isCancelled else { return }` before assigning `tasks` and ignores `CancellationError` so normal search cancellation never surfaces an error alert or overwrites newer results with stale ones.
- **Synchronous index capture before suspension**: `deleteTasks(at offsets:)` maps `offsets` to `[UUID]` synchronously on `@MainActor` *before* the first `await`, avoiding out-of-bounds crashes if `tasks` changes across a suspension point.
- **Resilient input handling**: `addTask()` clears `newTaskTitle` immediately for responsive UX, but restores `trimmed` if persistence throws (as long as the user hasn't started typing something else).
- **Explicit `async` ViewModel methods**: Exposing `async` methods (`loadTasks()`, `addTask()`, `toggleCompletion(for:)`, `deleteTasks(at:)`) instead of spawning unstructured `Task {}` internally lets callers (SwiftUI `.refreshable`, `.task`, and Swift Testing `@Test` functions) `await` completion deterministically without sleeps or race conditions.

---

## 5. Testing Strategy (`TaskManagerTests/TaskManagerTests.swift`)

The architecture enables three distinct test layers under Swift 6 strict concurrency using Apple's **Swift Testing** framework:

1. **Persistence Actor Tests (`TaskStoreTests`)**
   - Uses `ModelConfiguration(isStoredInMemoryOnly: true)` and instantiates `TaskStore` via `Task.detached`, testing real SwiftData `#Predicate` filtering, `SortDescriptor` + incomplete-first ordering, deletion, and unknown-ID handling.
2. **Isolated ViewModel Tests (`TaskListViewModelTests` + `MockTaskStore`)**
   - Injects a private `actor MockTaskStore: TaskStoreProtocol` via `TaskListViewModel(store:)`, enabling fast, deterministic verification of whitespace trimming, blank-input rejection, error handling + input restoration, completion toggling, and deletion without touching SQLite.
3. **End-to-End Integration Test (`endToEndSwiftDataIntegration`)**
   - Wires `TaskListViewModel(modelContainer:)` to an in-memory `ModelContainer`, writes via one ViewModel instance, and verifies persistence by loading from a fresh ViewModel backed by the same container.

---

## 6. Trade-Offs & Potential Extensions

- **Manual Reload vs. Live Observation**: Because `@Query` is intentionally avoided, `TaskListViewModel` refreshes after its own mutations and via `.task(id:)` / `.refreshable`. If external writers (e.g., widgets, App Intents, or CloudKit sync) later modify the same store while the app is open, `TaskStore` can expose an `AsyncStream<Void>` observing `ModelContext.didSave` or `NSPersistentStoreRemoteChange` notifications so the ViewModel reloads automatically.
- **Search Debouncing**: Rapid typing cancels in-flight fetches via `.task(id:)`, which works well for small/medium datasets. For very large datasets, adding a short `try await Task.sleep(for: .milliseconds(200))` inside `.task(id: viewModel.searchText)` before calling `loadTasks()` will debounce queries before hitting SQLite.
- **Pagination**: `TaskStore.fetchTasks` can easily accept `limit` and `offset` parameters mapped directly onto `FetchDescriptor.fetchLimit` and `FetchDescriptor.fetchOffset` without changing the concurrency model.
