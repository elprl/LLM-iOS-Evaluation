# Architecture

This document describes how TaskManager is structured, why it is
structured that way, and the invariants future changes must preserve.
It describes the code as it exists; code comments state *what* a type
does, this document states *why* it does it that way.

## 1. What the app is

A minimal iOS task list: add a task, toggle it complete/incomplete,
delete it (swipe or trailing swipe), pull to refresh. Persistence is
local SwiftData. The app exists as much as a **concurrency worked
example** as a task list: every design decision below is driven by one
goal —

> **Swift 6 strict concurrency, `async`/`await` everywhere, and no
> "sendability hell": no non-`Sendable` `@Model` ever crosses an actor
> boundary, and no `ModelContext` ever leaves the data layer.**

Verified state: clean `build-for-testing` with no Swift warnings under
strict concurrency; 5/5 unit tests pass; UI launch test passes.

## 2. Layering

```
┌─────────────────────────────────────────────────────────────┐
│ View            ContentView, TaskRow                         │
│                 SwiftUI only. No @Query, no ModelContext.    │
└───────────────────────────┬─────────────────────────────────┘
                            │ @State, Task { await … }
┌───────────────────────────▼─────────────────────────────────┐
│ View model      TaskListViewModel (@MainActor @Observable)   │
│                 UI state as [TaskSnapshot] only.             │
└───────────────────────────┬─────────────────────────────────┘
                            │ await (actor hop)
┌───────────────────────────▼─────────────────────────────────┐
│ Repository      TaskRepository (@ModelActor)                  │
│                 Sole owner of the isolated ModelContext.     │
└───────────────────────────┬─────────────────────────────────┘
                            │ fetch / insert / delete / save
┌───────────────────────────▼─────────────────────────────────┐
│ Persistence     TaskItem (@Model) in a ModelContainer        │
│                 Non-Sendable; confined to this layer.        │
└─────────────────────────────────────────────────────────────┘

Boundary rule: the only representation of a task that crosses the
repository boundary is TaskSnapshot (a Sendable value type).
```

### File map

| Path | Contents |
|---|---|
| `TaskManager/TaskManagerApp.swift` | Composition root: builds the container + repository once. |
| `TaskManager/Models/TaskItem.swift` | `@Model` persistence entity. |
| `TaskManager/Models/TaskSnapshot.swift` | `Sendable` DTO used by UI layers. |
| `TaskManager/Repositories/TaskRepository.swift` | `@ModelActor` data access. |
| `TaskManager/ViewModels/TaskListViewModel.swift` | `@MainActor @Observable` view model. |
| `TaskManager/Views/ContentView.swift` | List, composer, row subview, preview. |
| `TaskManagerTests/TaskManagerTests.swift` | Async tests over an in-memory store. |

The Xcode project uses a file-system-synchronized root group, so new
`.swift` files added under `TaskManager/` are compiled automatically;
no `project.pbxproj` file lists need hand-editing.

## 3. Data flow

### Initial load and pull-to-refresh

```
ContentView (.task) ──await──▶ TaskListViewModel.load()
                                   │ generation++
                                   ▼
                             TaskRepository.fetchTasks()   (off main actor)
                                   │ FetchDescriptor, newest first
                                   ▼ map { $0.snapshot() }
                             [TaskSnapshot]  ← only this crosses back
                                   ▼
                             viewModel.tasks = …  → Observation re-renders List
```

### Add / toggle / delete

All three follow the same shape: the view calls an `async` view-model
method inside a fire-and-forget `Task { }`; the view model awaits the
repository; the repository mutates and saves **inside its own actor**;
the returned snapshot patches the view model's value-type array. No
mutation ever triggers a refetch, and no row is dropped locally until
the save has succeeded.

## 4. The code that carries the design

### 4.1 The boundary: `@Model` in, `Sendable` out

```swift
// Models/TaskItem.swift — persistence entity only
@Model
final class TaskItem {
    @Attribute(.unique) var id: UUID
    var title: String
    var isCompleted: Bool
    var createdAt: Date

    init(id: UUID = UUID(), title: String,
         isCompleted: Bool = false, createdAt: Date = .now) { … }

    /// Sendable value-type copy, safe to hand to the view model / UI.
    func snapshot() -> TaskSnapshot {
        TaskSnapshot(id: id, title: title,
                     isCompleted: isCompleted, createdAt: createdAt)
    }
}
```

```swift
// Models/TaskSnapshot.swift — the ONLY representation that leaves
// the background actor.
struct TaskSnapshot: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var isCompleted: Bool
    var createdAt: Date
}
```

### 4.2 The background query: `@ModelActor`

```swift
// Repositories/TaskRepository.swift
@ModelActor
actor TaskRepository {

    func fetchTasks() async throws -> [TaskSnapshot] {
        let descriptor = FetchDescriptor<TaskItem>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor).map { $0.snapshot() }
    }

    func addTask(title: String) async throws -> TaskSnapshot {
        let task = TaskItem(title: title)
        modelContext.insert(task)
        try modelContext.save()
        return task.snapshot()
    }

    func toggleTask(id: UUID) async throws -> TaskSnapshot? {
        let targetID = id
        let descriptor = FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.id == targetID }
        )
        guard let task = try modelContext.fetch(descriptor).first else {
            return nil
        }
        task.isCompleted.toggle()
        try modelContext.save()
        return task.snapshot()
    }

    func deleteTasks(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        for id in ids {
            let targetID = id
            let descriptor = FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.id == targetID }
            )
            if let task = try modelContext.fetch(descriptor).first {
                modelContext.delete(task)
            }
        }
        try modelContext.save()   // one save for the whole batch
    }
}
```

`@ModelActor` supplies an actor-isolated `modelContext`, and because it
is an `actor` it is itself `Sendable` — which is what lets the view
model hold a reference to it without any isolation casts.

### 4.3 The view model: `@MainActor @Observable`

```swift
// ViewModels/TaskListViewModel.swift
@MainActor
@Observable
final class TaskListViewModel {
    private(set) var tasks: [TaskSnapshot] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let repository: TaskRepository
    @ObservationIgnored private var loadGeneration = 0

    init(repository: TaskRepository) {
        self.repository = repository
    }
```

Load uses a generation token so a newer load supersedes an in-flight
one instead of letting stale results clobber fresher state:

```swift
func load() async {
    loadGeneration += 1
    let generation = loadGeneration
    isLoading = true

    do {
        let fetched = try await repository.fetchTasks()
        guard generation == loadGeneration else { return }
        tasks = fetched
        errorMessage = nil
    } catch is CancellationError {
        // Superseded/cancelled: the current generation owns state.
    } catch {
        guard generation == loadGeneration else { return }
        errorMessage = error.localizedDescription
    }

    if generation == loadGeneration {
        isLoading = false
    }
}
```

Delete captures `Sendable` ids *before* suspending, and only removes
rows after the save succeeds:

```swift
func deleteTasks(at offsets: IndexSet) async {
    // Capture Sendable ids BEFORE the first suspension point.
    let ids = offsets.compactMap { index in
        tasks.indices.contains(index) ? tasks[index].id : nil
    }
    guard !ids.isEmpty else { return }

    do {
        try await repository.deleteTasks(ids: ids)
        tasks.removeAll { ids.contains($0.id) }
        errorMessage = nil
    } catch is CancellationError {
        // Leave state untouched.
    } catch {
        errorMessage = error.localizedDescription
    }
}
```

### 4.4 The view: no `@Query`, no context

```swift
// Views/ContentView.swift
struct ContentView: View {
    @State private var viewModel: TaskListViewModel
    @State private var newTaskTitle = ""

    init(repository: TaskRepository) {
        _viewModel = State(initialValue: TaskListViewModel(repository: repository))
    }

    var body: some View {
        NavigationStack { … }
            .task { await viewModel.load() }          // first load
        // List rows:  .refreshable { await viewModel.load() }
        // Delete:     .onDelete { offsets in
        //                 Task { await viewModel.deleteTasks(at: offsets) } }
    }
}
```

### 4.5 Composition root

```swift
// TaskManagerApp.swift
@main
struct TaskManagerApp: App {
    private let taskRepository: TaskRepository

    init() {
        do {
            let schema = Schema([TaskItem.self])
            let configuration = ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: false
            )
            let container = try ModelContainer(for: schema,
                                               configurations: [configuration])
            taskRepository = TaskRepository(modelContainer: container)
        } catch {
            fatalError("Could not create TaskRepository: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup { ContentView(repository: taskRepository) }
    }
}
```

Note there is deliberately **no `.modelContainer(...)`** on the scene —
nothing in the UI layer holds a `ModelContext`.

## 5. Decisions and rationale

### D1 — Swift 6 with strict concurrency, no implicit isolation

The project sets `SWIFT_VERSION = 6.0` and
`SWIFT_STRICT_CONCURRENCY = complete` for every target, and removes
the template's `SWIFT_APPROACHABLE_CONCURRENCY` /
`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.

*Why:* implicit `@MainActor` isolation hides the real concurrency
design and makes "everything is main-actor by accident" look safe.
Explicit isolation forces every type to declare where it lives, which
is what makes the actor boundary in §2 legible — and what makes the
compiler catch a leaked `@Model` at compile time instead of as a data
race. The deployment target (iOS 26.5) already supports all APIs used.

### D2 — MVVM with `@Observable`, not `ObservableObject`/Combine

The view model is `@MainActor @Observable final class`; views read
its stored properties directly and Observation invalidates only the
views that accessed them.

*Why:* it removes publisher plumbing and manual `$` bindings, and
pairs naturally with `@MainActor` isolation — all UI state lives on
one actor, so reads from `body` need no synchronization. Stored
properties are `private(set)`: views may observe, never mutate.
Dependencies (`repository`) and bookkeeping (`loadGeneration`) are
`@ObservationIgnored` because they are not view state.

### D3 — Background query via `@ModelActor`, not `@Query`

The SwiftData template queries with `@Query` + `@Environment(\.modelContext)`
directly in the view, which runs on the main actor and hands non-`Sendable`
`@Model` instances to SwiftUI.

*Why:* moving the query behind an `@ModelActor` moves every fetch,
insert, mutation, and save onto a dedicated executor with its own
isolated `modelContext`. The UI never touches SwiftData at all.

*Trade-off accepted:* `@Query` gives automatic re-rendering when the
store changes. This design instead loads explicitly (`.task`,
`.refreshable`) and patches state from mutation return values. That is
sufficient for a single-client local store, and it keeps "who caused
this UI update" explicit. If a second writer (e.g. background sync)
appears, re-introducing live observation — still behind the DTO
boundary — is the right revisit point.

### D4 — A `Sendable` DTO at every boundary

`TaskSnapshot` is a plain struct; `@Model` instances are confined to
`TaskRepository`.

*Why:* this is the single decision that eliminates sendability hell.
There is no type in the app that both needs to be a SwiftData model
and to cross an actor, so there is never a reason to reach for
`nonisolated(unsafe)`, isolation casts, or `assumeIsolated`. Copying
four scalars per task is cheap and buys value semantics: patching
`tasks[index] = updated` cannot alias or race with persisted state.

### D5 — Stable `UUID` identity, not object identity

`TaskItem.id` is `@Attribute(.unique)`, generated at init, and carried
through `TaskSnapshot`.

*Why:* across an actor boundary there is no object identity to refer
to. Every repository mutation is keyed by `id` (toggle/delete), and
the view model locates rows with `firstIndex(where: { $0.id == id })`
rather than by array offset — offsets are only used at the moment of
deletion, captured immediately into ids before any suspension.

### D6 — Named `TaskItem`, not `Task`

*Why:* a `@Model` named `Task` shadows Swift's async `Task { }` in
views and produces baffling "trailing closure passed to parameter of
type `any BackingData<Task>`" errors. The rename is invisible in the UI
and removes an entire class of confusion.

### D7 — Repository API shape: plain inputs, snapshots out, `async throws`

Every method takes only `String`/`UUID`/`[UUID]` and returns a
`TaskSnapshot`, `TaskSnapshot?`, or `Void`; all are `async throws`.

*Why:* the signature itself enforces D4 — you cannot pass a model in
or get one out. `async` is used uniformly (even where the underlying
fetch is synchronous) so callers always treat persistence as fallible,
suspending work, and future I/O (e.g. a sync backend) slots in without
changing call sites. `toggleTask` returns `nil` for an unknown id
rather than throwing, because "already deleted" is a benign race, not
an error.

*Implementation details worth preserving:* the `#Predicate` captures
a local `let targetID`, not the parameter directly; toggle/delete do
fetch-by-id (simple and correct at this scale) rather than building an
array-membership predicate; batch delete saves **once** after all
deletions, so a partial failure does not leave a half-applied batch
persisted.

### D8 — No optimistic UI; patch from the returned snapshot

Add/toggle/delete await the repository and then update `tasks` from
what came back. Delete only removes rows after the save succeeds;
blank titles are rejected in the view model *before* any `await`.

*Why:* with a single local store, round-trip cost is negligible, and
this ordering guarantees the UI never displays state the store does
not have. Optimistic updates would need rollback logic on every error
path for no perceptible gain here.

### D9 — Superseding loads via a generation counter

`load()` increments `loadGeneration` and discards any result that is
no longer current (including not clearing `isLoading`, which the newer
call owns). Cancellation errors are swallowed rather than surfaced.

*Why:* `.task` + `.refreshable` can overlap. Without this guard, a
slow earlier fetch could overwrite a newer one or flash `isLoading`
off early — classic async UI races that no amount of actor isolation
prevents, because the *sequence* is the bug, not shared state.
MainActor serialization makes the counter itself race-free.

### D10 — Errors become UI state; view-model methods don't throw

View-model methods are non-throwing. `CancellationError` is ignored;
other errors set `errorMessage = error.localizedDescription`, shown as
a dismissible-by-next-success banner above the list.

*Why:* views call these from fire-and-forget `Task { }` blocks, where a
thrown error has nowhere meaningful to go. Surfacing it as observable
state keeps every failure path visible and testable, at the cost of
typed errors — acceptable when the only backend is local SwiftData.
(If richer error handling becomes necessary, introduce a typed
domain-error enum in the repository; do not make view methods throw.)

### D11 — View-model ownership via `@State(initialValue:)`

`ContentView` builds its view model from the injected repository:

```swift
init(repository: TaskRepository) {
    _viewModel = State(initialValue: TaskListViewModel(repository: repository))
}
```

*Why:* constructing a `@MainActor`-isolated class from `App.init()`
(non-isolated) is rejected by the compiler. Creating it as
`@State` initial value defers construction to view creation, which
happens on the main actor, and gives the view model exactly one owner
with the right lifetime (the list screen). The repository itself —
an actor reference — is `Sendable`, so passing it into the view's
initializer is safe.

### D12 — Views fire-and-forget with `Task { await … }`

Row toggles, swipe actions, and deletes wrap the `await` in a local
`Task { }`; `.task` and `.refreshable` are used where the system
should own cancellation (initial load / pull-to-refresh).

*Why:* a view's action closures are synchronous, so an explicit task
is the only way to call an `async` view-model method. The task
inherits main-actor isolation from its context, so it suspends on the
repository hop and resumes on the main actor — no hops written by
hand. State changes flow back through `@Observable`, not through
return values.

### D13 — Composition root builds persistence once; fail fast

`TaskManagerApp.init()` creates exactly one `ModelContainer` and one
`TaskRepository`, stored for the app's lifetime, and `fatalError`s if
container creation fails.

*Why:* a single repository instance means a single `ModelContext`,
which is what SwiftData requires (concurrent contexts on one store
are a source of conflicts). Failing fast on container creation is
deliberate: silently falling back to an in-memory store would make
the app appear to work while losing every task on relaunch.

*Known operational consequence:* `TaskItem.id` is mandatory, so a
store created by the old template `Item` model cannot be migrated
lightweight — the first launch against such a stale store hits this
`fatalError`. Delete the app / erase the simulator once after this
rewrite; there is no user data to preserve in a template store.
Real schema evolution (defaults on added attributes, versioned
schemas) is out of scope for a fresh-schema app.

### D14 — Ordering lives in the repository

Sorting is `SortDescriptor(\.createdAt, order: .reverse)` in the
fetch descriptor; after an append the view model re-sorts with the
same rule.

*Why:* one definition of "newest first" at the source keeps the UI
list and any future consumer consistent, instead of sorting ad hoc in
each view.

### D15 — Testing exercises the boundary, not internals

Tests build a repository over an `isStoredInMemoryOnly` container,
call it directly (fetch/add/toggle/delete), and run one `@MainActor`
test through `TaskListViewModel`. No test touches a `ModelContext` or
a `@Model` instance.

*Why:* these tests prove the actual risk area — actor hops, snapshot
mapping, generation-free mutation patching, trimming/validation —
through the public API. They also run without a simulator store,
so they are unaffected by D13's stale-store caveat. The only UI test
is the template launch smoke test.

## 6. Invariants for future changes

1. **No `@Model` outside `TaskRepository`.** If you need a field in the
   UI, add it to `TaskSnapshot` and map it in `snapshot()`.
2. **No `ModelContext` in views or the view model.** Mutations go
   through `TaskRepository`'s `async throws` methods.
3. **Capture `Sendable` values before every `await`.** Never hold a
   reference into mutable view-model state across a suspension point.
4. **Key everything by `id`.** Offsets are UI-local and transient;
   convert to ids immediately.
5. **Don't add `nonisolated(unsafe)` or isolation casts.** If the
   compiler complains, the boundary in §2 has been breached — fix the
   type crossing it, not the diagnostic.
6. **Keep view-model state `private(set)` and snapshot-only.**
7. **New loads supersede old ones** (D9); new mutation errors go to
   `errorMessage` (D10), not into thrown view-method errors.

## 7. Deliberately not done

- No repository protocol / dependency-injection container: one concrete
  actor is the only data source; a protocol would add indirection for
  no current benefit. Add one if a second implementation or mocking
  need actually appears.
- No edit-task screen, detail view, search/filter, or pagination:
  `FetchDescriptor` already supports limits/offsets when the list
  grows beyond "fetch all".
- No CloudKit/sync, undo, or optimistic updates (see D3, D8, D13).
- No Combine anywhere; observation is `@Observable`-only.
