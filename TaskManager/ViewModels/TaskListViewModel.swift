import Foundation
import Observation

/// The view model: observable UI state plus `async` intent methods.
///
/// Concurrency strategy (this is what keeps the app out of Sendable hell):
/// - The class is `@MainActor`, so all observable state lives on the main
///   actor and SwiftUI can read it directly — no `nonisolated`, no
///   `@unchecked Sendable`, no `sending`.
/// - Its only dependency is `TaskStore`, a `@ModelActor` (Sendable by
///   construction). Every call into it is `await`ed.
/// - Everything crossing the actor boundary is a value type (`String`,
///   `UUID`, `[TaskListItem]`), which is Sendable automatically.
@MainActor
@Observable
final class TaskListViewModel {
    // MARK: - Observable UI state

    private(set) var items: [TaskListItem] = []
    var searchText = ""
    var filter: TaskFilter = .all
    var errorMessage: String?

    /// Drives `.task(id:)` in the view so search/filter changes re-run the
    /// background query automatically (and cancel the previous run).
    var queryKey: QueryKey { QueryKey(searchText: searchText, filter: filter) }

    struct QueryKey: Hashable {
        var searchText: String
        var filter: TaskFilter
    }

    // MARK: - Dependencies

    private let store: TaskStore

    init(store: TaskStore) {
        self.store = store
    }

    // MARK: - Intents

    func load() async {
        do {
            items = try await store.fetchItems(search: searchText, filter: filter)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addTask(title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await store.addTask(title: trimmed)
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggle(_ item: TaskListItem) async {
        do {
            try await store.setDone(!item.isDone, forTaskWithID: item.id)
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ item: TaskListItem) async {
        do {
            try await store.delete(id: item.id)
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}