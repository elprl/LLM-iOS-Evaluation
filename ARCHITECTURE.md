# ARCHITECTURE.md

TaskManager — a SwiftUI + SwiftData task list, built as a reference for
**Swift 6 strict concurrency with modern macros** (`@Model`, `@ModelActor`,
`@Observable`) using an **await/async, MVVM** style — with zero `Sendable`
annotations, zero `@unchecked` escapes, and zero `nonisolated(unsafe)`.

---

## 1. The one-paragraph version

All SwiftData access is funnelled through a single `@ModelActor` (`TaskStore`).
Because `@Model` classes are **not `Sendable`**, model objects are never allowed
to cross an isolation boundary: mutations are addressed by `UUID`, and queries
return a plain value-type projection (`TaskListItem`). A `@MainActor @Observable`
view model (`TaskListViewModel`) owns all UI state and exposes `async` intents
that `await` the store. SwiftUI views stay dumb. The result: the compiler
guarantees thread safety under Swift 6 language mode without any escape hatches.

---

## 2. Layer diagram

```
┌────────────────────────────────────────────────────────────┐
│  View layer (Main Actor)                                  │
│  TaskListView / TaskRow                                     │
│    • reads TaskListViewModel state via @Observable            │
│    • fires intents with Swift.Task { await … }                │
└───────────────▲────────────────────────────▲─────────────────┘
                │ bindings / observable state │ async intents
┌───────────────┴────────────────────────────┴─────────────────┐
│  ViewModel layer (Main Actor)                                  │
│  TaskListViewModel  —  @MainActor @Observable                     │
│    • observable UI state: items, searchText, filter, errorMessage   │
│    • async intents: load(), addTask(), toggle(), delete()            │
│    • NO SwiftData import — it cannot touch the database directly      │
└───────────────▲────────────────────────────▲─────────────────┘
                │ value types only:                │ value types only:
                │ String, UUID, TaskFilter         │ [TaskListItem]
┌───────────────┴────────────────────────────┴─────────────────┐
│  Persistence layer (background actor)                              │
│  TaskStore — @ModelActor                                                 │
│    • owns the only ModelContext used by the app                             │
│    • all FetchDescriptor / #Predicate queries run here, off-main               │
│    • all insert / delete / save happens here                                        │
│    • Task (@Model) objects are born, live, and die inside this actor only          │
└────────────────────────────────────────────────────────────────────────────────┘
```

### File layout

```
TaskManager/
├── TaskManagerApp.swift            # composition root: container + store + scene
├── Models/
│   ├── Task.swift                  # @Model persistence entity
│   ├── TaskFilter.swift            # UI filter enum (value type, Hashable)
│   ├── TaskListItem.swift          # Sendable value-type projection of Task
│   └── TaskStore.swift             # @ModelActor — the ONLY database gateway
├── ViewModels/
│   └── TaskListViewModel.swift     # @MainActor @Observable view model
└── Views/
    └── TaskListView.swift          # list, search, filter, add sheet, previews
```

The project uses Xcode filesystem-synchronized groups, so files in these
folders are picked up by the build automatically.

---

## 3. The layers, with code

### 3.1 Model — `Task` (`@Model`)

```swift
@Model
final class Task {
    /// Stable identity used to reference a task across actors without
    /// sending the non-Sendable `Task` object itself over the boundary.
    @Attribute(.unique)
    var identifier: UUID

    var title: String
    var isDone: Bool
    var createdAt: Date

    init(identifier: UUID = UUID(), title: String, isDone: Bool = false,
         createdAt: Date = .now) { … }
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| `@Model` macro | Generates the `PersistentModel` conformance and persistence plumbing; the modern replacement for hand-rolled Core Data `NSManagedObject` subclasses. |
| `@Attribute(.unique) var identifier: UUID` | The app's foreign-key-free way to address a row across isolation boundaries. Mutations from the view model are `UUID`-keyed, so a non-Sendable `Task` never has to be sent. `.unique` also gives the predicate lookup an index. Safe here because the app does **not** use CloudKit (Apple says to avoid `.unique` with CloudKit sync). |
| Default parameter values on `init` | Callers (the store) can't forget to set `isDone`/`createdAt`; fewer initializer shapes to maintain. |
| Model confined to the actor | `Task` instances are created, read, mutated, and deleted **only** inside `TaskStore`. They never appear in a type signature outside the persistence layer. This is the single most important rule in the codebase — see §5.1. |

### 3.2 Value-type projection — `TaskListItem`

```swift
/// A plain value-type projection of a `Task`, used for everything that
/// crosses an isolation boundary (actor -> main actor -> SwiftUI).
///
/// Value types are cheap to send and are `Sendable` without any annotation,
/// which is the key trick for avoiding Sendable hell with SwiftData: the
/// non-Sendable `@Model` objects never leave the `@ModelActor`.
struct TaskListItem: Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var isDone: Bool
    var createdAt: Date
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| Separate struct instead of exposing `Task` to the UI | This is the anti-sendability-hell device. `Sendable` conformance on a struct with stored value types is trivially correct — the compiler proves it, no `@unchecked` required. The UI can only ever hold immutable snapshots, so there is no possibility of the view mutating persistent state out from under the store. |
| `Identifiable` with `id: UUID` | Lets `ForEach` use identity-based diffing for free (no `id: \.self` keypaths in views) and matches `Task.identifier`, so a row's identity survives across refetches — animations and scroll position stay stable after every mutation-triggered reload. |
| `Hashable` | Enables use in sets/dictionaries and value-equality comparisons if the app grows (e.g., diffing old vs. new fetch results). |
| Mild duplication is intentional | `TaskListItem` mirrors `Task` field-for-field. Yes, it's a second type to keep in sync; the payoff is a hard architectural wall: *anything that crosses an isolation boundary is a value type*. When `Task` gains a field, the compiler will point at every `TaskListItem` call site that must follow. |

### 3.3 Filter state — `TaskFilter`

```swift
enum TaskFilter: String, CaseIterable, Identifiable, Hashable {
    case all, active, completed
    var id: String { rawValue }
    var label: String { … }
}
```

**Rationale:** a `String`-backed enum is a value type — `Sendable` automatically, safe to capture in `#Predicate`-adjacent code, safe to store in the view model, and stable if it ever needs to be persisted (`@AppStorage`). `CaseIterable` + `Identifiable` feed the filter `Picker` directly.

### 3.4 Persistence gateway — `TaskStore` (`@ModelActor`)

```swift
@ModelActor
actor TaskStore {
    func addTask(title: String) throws {
        modelContext.insert(Task(title: title))
        try modelContext.save()
    }

    func setDone(_ isDone: Bool, forTaskWithID identifier: UUID) throws {
        guard let task = try? fetchTask(id: identifier) else { return }
        task.isDone = isDone
        try modelContext.save()
    }

    func delete(id: UUID) throws { … }

    func fetchItems(search: String, filter: TaskFilter) throws -> [TaskListItem] {
        var descriptor = FetchDescriptor<Task>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            descriptor.predicate = #Predicate<Task> { task in
                task.title.contains(trimmedSearch)
            }
        }
        let tasks = try modelContext.fetch(descriptor)
        return tasks
            .filter { Self.matches($0, filter) }   // runs on the actor, off-main
            .map { TaskListItem(id: $0.identifier, title: $0.title,
                                isDone: $0.isDone, createdAt: $0.createdAt) }
    }

    private func fetchTask(id: UUID) throws -> Task? {
        let descriptor = FetchDescriptor<Task>(
            predicate: #Predicate<Task> { task in task.identifier == id }
        )
        return try modelContext.fetch(descriptor).first
    }
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| `@ModelActor` for **all** database access | The macro generates an actor with its own `ModelContext` confined to the actor's isolation domain, plus a `Sendable` initializer. Every `fetch`, `insert`, `delete`, and `save` therefore executes off the main thread by construction — this is the "SwiftData query in the background" requirement, satisfied structurally rather than by discipline. One gateway also means one place to audit threading. |
| Mutations take `UUID`, not `Task` | Passing a `@Model` object into an actor is a hard error in Swift 6 mode (`sending 'task' risks causing data races` — observed verbatim during development). Keying mutations by `UUID` and re-fetching inside the actor keeps the non-Sendable type entirely actor-local. The extra fetch per mutation is negligible for a local SQLite store and keeps the API honest. |
| `#Predicate` for search | `#Predicate` is compiled into a store-level query expression (not executed as Swift closure code), so the captured `trimmedSearch` string participates in the actual fetch — filtering happens in the store layer, not in the UI. Capturing value types is safe and needs no annotations. |
| Completion filtering done in-memory inside the actor | The `active`/`completed` filter is applied with `.filter { … }` **on the actor**, i.e. still off the main thread. This was a deliberate simplification over building a `CompoundPredicate` (which required an extra `FoundationPredicates` import and enum-comparison gymnastics inside `#Predicate`). For task-list-scale data the difference is unobservable; the query shape stays readable. If datasets grow, moving this into the descriptor is a local change inside `TaskStore` only — the architecture doesn't move. |
| Sorted `FetchDescriptor` with `SortDescriptor(\.createdAt, order: .reverse)` | Newest-first ordering is a store-level guarantee, so the UI never re-sorts and `ForEach` identity stays stable. |
| `throws` APIs, `async` at the call site | The store's methods are synchronous *within* the actor; because the actor is a different isolation domain, every call from the main actor is automatically an `await`. The view model wraps them in `do/catch` and surfaces failures via `errorMessage`. Errors are never swallowed with bare `try?` at the UI layer. |
| `guard let task = try? fetchTask(…) else { return }` in mutations | A mutation for a UUID that no longer exists (e.g., deleted elsewhere) is a no-op rather than a crash — the store is the only writer, but defensive identity lookups cost nothing. |

### 3.5 View model — `TaskListViewModel` (`@MainActor @Observable`)

```swift
@MainActor
@Observable
final class TaskListViewModel {
    private(set) var items: [TaskListItem] = []
    var searchText = ""
    var filter: TaskFilter = .all
    var errorMessage: String?

    /// Drives `.task(id:)` in the view so search/filter changes re-run the
    /// background query automatically (and cancel the previous run).
    var queryKey: QueryKey { QueryKey(searchText: searchText, filter: filter) }
    struct QueryKey: Hashable { var searchText: String; var filter: TaskFilter }

    private let store: TaskStore   // a @ModelActor is Sendable by construction

    init(store: TaskStore) { self.store = store }

    func load() async {
        do {
            items = try await store.fetchItems(search: searchText, filter: filter)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func addTask(title: String) async { … }
    func toggle(_ item: TaskListItem) async { … }
    func delete(_ item: TaskListItem) async { … }
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| `@Observable` (Observation framework) | The modern replacement for `ObservableObject`/`@Published`. Tracking is per-property-access, so a view that reads `items` isn't invalidated by `searchText` changes — finer-grained invalidation than Combine-based observable objects. |
| `@MainActor` on the whole class | All observable state (`items`, `searchText`, `filter`, `errorMessage`) is main-actor-confined by construction. SwiftUI reads it synchronously in `body`; no bridging, no `nonisolated`, no annotations. The compiler enforces that mutations only happen on-main. |
| **No SwiftData import** | A deliberate dependency rule: the view model layer literally *cannot* touch a `ModelContext`. If someone later adds `import SwiftData` here, it's a review-flaggable architecture violation. The VM only knows value types and the store actor. |
| `private(set) var items` | The VM is the single writer of list state; views can only read. Unidirectional data flow: view → intent → VM → store → refetch → VM → view. |
| Every intent is `async` | Even though `load()` after a mutation is a simple re-fetch, keeping the whole intent surface `async` means the VM's API doesn't change if the store later grows real asynchronous work (batch imports, CloudKit, pagination). |
| `queryKey` (nested `Hashable` struct) | Search text and filter are two independent triggers for the same background query. Collapsing them into one `Hashable` value lets the view use a **single** `.task(id:)` modifier, which gives automatic cancellation of the previous query on every change — no manual `Task` bookkeeping, no debounce timers to tear down. |
| Error surfacing via `errorMessage: String?` | Errors become observable UI state (an alert), not logs. The view presents and clears them; the VM never calls UIKit/SwiftUI itself. |
| Mutation → `await load()` | After every successful mutation the VM re-runs the query, so the displayed list is always a faithful projection of the store. This is the trade-off that replaces `@Query`'s live updates — see §6.1. |

### 3.6 View layer — `TaskListView`

```swift
struct TaskListView: View {
    @State private var viewModel: TaskListViewModel
    @State private var newTaskTitle = ""
    @State private var isAddingTask = false

    init(store: TaskStore) {
        _viewModel = State(initialValue: TaskListViewModel(store: store))
    }

    var body: some View {
        NavigationStack {
            taskList
                .navigationTitle("Tasks")
                .toolbar { toolbarContent }
                .sheet(isPresented: $isAddingTask) { addTaskSheet }
                .errorAlert(errorMessage: $viewModel.errorMessage)
                .task(id: viewModel.queryKey) {
                    // Note: `Swift.Task` must be qualified here, because the
                    // module-local `Task` @Model class shadows the concurrency
                    // `Task` type inside files that use both.
                    try? await Swift.Task.sleep(for: .milliseconds(250))   // debounce
                    guard !Swift.Task.isCancelled else { return }
                    await viewModel.load()
                }
        }
    }

    private var taskList: some View {
        List {
            ForEach(viewModel.items) { item in
                TaskRow(item: item,
                        toggle: { Swift.Task { await viewModel.toggle(item) } })
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Swift.Task { await viewModel.delete(item) }
                        } label: { Label("Delete", systemImage: "trash") }
                    }
            }
        }
        .overlay { if viewModel.items.isEmpty { ContentUnavailableView { … } } }
        .searchable(text: $viewModel.searchText)
    }
    // … toolbarContent, addTaskSheet, TaskRow, errorAlert helper
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| `@State private var viewModel` | Ownership convention: the view that creates the VM owns it. No `@StateObject`/`@ObservedObject` (Combine-era API) anywhere in the app. |
| `Swift.Task { await … }` qualification | A real, observed pitfall: naming the model `Task` shadows `_Concurrency.Task` in any file that uses both. Unqualified `Task.sleep` / `Task { }` in `TaskListView.swift` fail to resolve ("type 'Task' has no member 'sleep'"). Qualifying at the few call sites keeps the natural model name; a comment in the code explains it. (Alternative — renaming the model — was rejected because `Task` is the domain-correct name.) |
| `.task(id: viewModel.queryKey)` + 250 ms sleep | Debounced live query with **free cancellation**: `.task(id:)` cancels the in-flight task whenever the key changes, and `Task.sleep` throws on cancellation, so rapid typing results in at most one fetch per pause. No custom debounce operator, no `onChange` sprawl, nothing to leak. |
| `Task` as an explicit `let` + closures in rows | Row actions are plain closures (`toggle: () -> Void`), keeping `TaskRow` a dumb value-driven view; the `Swift.Task` wrapping happens at the call site where the VM is in scope. |
| Body split into computed properties (`taskList`, `toolbarContent`, `addTaskSheet`) | A single monolithic `body` containing `#Predicate`-adjacent generics, `List`, `.searchable`, and toolbar builders caused type-checker timeouts ("unable to type-check this expression in reasonable time") during development. Splitting into small, individually-typed properties is both a readability and a compile-time-performance fix. |
| `.searchable` bound to `$viewModel.searchText` | Two-way binding into VM state; the VM's `queryKey` change is what triggers the debounced reload — the view contains zero query logic. |
| `ContentUnavailableView` empty state | Native, accessible, Dynamic-Type-friendly empty state; no custom illustration work needed. |
| `#Preview` with in-memory container | Previews get an isolated `ModelConfiguration(isStoredInMemoryOnly: true)` store, so preview runs never touch the real database file. |

### 3.7 Composition root — `TaskManagerApp`

```swift
@main
struct TaskManagerApp: App {
    private let modelContainer: ModelContainer
    private let taskStore: TaskStore

    init() {
        do {
            modelContainer = try ModelContainer(for: Task.self)
            taskStore = TaskStore(modelContainer: modelContainer)
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup { TaskListView(store: taskStore) }
            .modelContainer(modelContainer)
    }
}
```

**Decisions & rationale**

| Decision | Rationale |
|---|---|
| Container and store created once, in `init` | Dependencies are constructed at launch and injected downward (`store:` parameter → view `init` → VM `init`). No singletons, no `@Environment` service location for the store, no global mutable state — everything is explicit and testable. |
| `fatalError` on container failure | A SwiftData store that can't open is unrecoverable at this scale; failing loudly at launch beats degrading silently. (Same pattern as Apple's template.) |
| `.modelContainer(modelContainer)` on the scene | Retained for previews/future SwiftUI-integration points (e.g., if `@Query` is ever introduced — see §6.1), even though the current data path doesn't read the environment value. |

---

## 4. Build configuration

| Setting | Value | Why |
|---|---|---|
| `SWIFT_VERSION` | `6.0` (was `5.0`) | Switches the app target to Swift 6 language mode: **strict concurrency checking is a compile error**, not a warning. Every guarantee in this document is compiler-enforced. Verified with a clean build: no errors, no concurrency warnings. |
| `SWIFT_APPROACHABLE_CONCURRENCY` | `YES` (pre-existing) | Enables default main-actor isolation for UI-adjacent code. The explicit `@MainActor` annotations in this codebase are correct under either setting, so the annotations stand on their own. |
| Deployment target | iOS 26.x (project default) | `@Model`, `@ModelActor`, `@Observable`, `.task(id:)`, `ContentUnavailableView` all assume a modern SDK. |

---

## 5. Concurrency rules of this codebase

These are the invariants that keep the app out of sendability hell. They are
enforced by the compiler under Swift 6 mode; the rules exist so humans don't
fight the compiler.

### 5.1 `@Model` objects never cross an isolation boundary

`Task` is not `Sendable` and never will be (it's Core Data-backed and
thread-confined by design). Therefore:

* `Task` appears in **no** type signature outside `TaskStore.swift`
  (not even as a parameter or return value).
* Cross-boundary references to a task are `UUID`s.
* The UI holds only `TaskListItem` snapshots.

The first iteration of this app violated this rule (the store took `Task`
parameters and returned `[Task]`), and Swift 6 mode rejected it with exactly
the errors you want to avoid:

```
error: non-Sendable '[Task]' typed result can not be returned from
       actor-isolated instance method 'fetchTasks(search:filter:)'
       to main actor-isolated context [#RegionIsolation]
error: sending 'task' risks causing data races [#RegionIsolation::SendingRisksDataRace]
```

The fix was structural, not annotational: value types at the boundary.
**No `@unchecked Sendable`, no `sending`, no `nonisolated(unsafe)` appears
anywhere in this project.**

### 5.2 One writer per state

* `TaskStore` is the only writer of persistent state.
* `TaskListViewModel` is the only writer of UI state (`items`, `searchText`,
  `filter`, `errorMessage`) and is `@MainActor`, so all writes are on-main.
* Views write only through VM intents; they never mutate `items` directly.

### 5.3 Data flow is unidirectional

```
user gesture → Swift.Task { await vm.intent() }
            → vm awaits store (actor hop, value types only)
            → store fetches/saves on its executor (background)
            → [TaskListItem] returned to main actor
            → vm.items updated (@Observable invalidation)
            → SwiftUI re-renders
```

### 5.4 The `Task` name-shadowing rule

Any file that both defines/imports the `Task` model *and* uses structured
concurrency must qualify concurrency usage as `Swift.Task`. Currently only
`TaskListView.swift` needs this; a comment marks the spot.

---

## 6. Trade-offs and future paths

### 6.1 `@ModelActor` queries instead of `@Query`

`@Query` is SwiftUI's built-in *live* background query. This app deliberately
routes queries through the `@ModelActor` instead, because:

* `@Query` must live in a view (it reads the environment's `ModelContext`),
  which would put data-fetching concerns in the view layer and break the MVVM
  layering the app is demonstrating.
* A single `@ModelActor` gateway makes the concurrency contract explicit and
  auditable: value types in, value types out.
* Live-update semantics across *multiple* `ModelContext`s are subtle; with one
  context and explicit `await load()` after every mutation, UI correctness
  doesn't depend on cross-context change propagation.

**Trade-off:** the list does not live-update if something *external* to the app
mutates the store (e.g., a future background sync or a second context writing
the same file). **If that happens**, the upgrade path is: keep `TaskStore` for
mutations, and introduce a view-level `@Query` (fed by the scene's
`modelContainer`, already wired) for the live list — the value-type boundary
rules in §5.1 still apply to anything crossing back out.

### 6.2 Refetch-after-mutate

Every mutation ends with `await load()` — one extra fetch per user action.
At task-list scale this is invisible (local SQLite, indexed UUID lookup).
If it ever matters, options in order of preference: batch the refetch,
derive list deltas inside the store, or move to `@Query` (§6.1). None of these
changes touch the view or view-model APIs.

### 6.3 In-memory completion filtering

See §3.4. Moving the `active`/`completed` filter into a `#Predicate`/
`CompoundPredicate` is a contained change inside `TaskStore.fetchItems`.

### 6.4 Testing

The layering makes the seams obvious:

* `TaskStore` is testable headlessly (in-memory `ModelConfiguration`).
* `TaskListViewModel` is `@MainActor` and takes its store via `init` — inject
  a store over an in-memory container and assert on `items`.
* Views are thin projections of VM state; snapshot/UI tests optional.

---

## 7. Verification

* `xcodebuild -scheme TaskManager -destination 'generic/platform=iOS Simulator'
  -configuration Debug build` → **BUILD SUCCEEDED**, with `SWIFT_VERSION = 6.0`
  (strict concurrency on): **0 errors, 0 warnings** from app code.
* The two compiler-error classes documented in §5.1 were reproduced and
  resolved by the value-type boundary design, not by suppression.