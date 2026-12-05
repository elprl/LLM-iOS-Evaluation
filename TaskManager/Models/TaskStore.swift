import Foundation
import SwiftData

/// All database access lives here, isolated to this actor.
///
/// `@ModelActor` gives the actor its own `ModelContext` confined to the
/// actor's isolation domain, plus a generated `Sendable`-safe initializer.
///
/// The Sendable contract for this API:
/// - Inputs are value types (`String`, `UUID`, `Bool`, `TaskFilter`).
/// - Outputs are value types (`[TaskListItem]`).
/// - `Task` (@Model) objects never cross the boundary, so no
///   `Sendable` annotations or `@unchecked` escapes are required anywhere.
@ModelActor
actor TaskStore {
    // MARK: - Mutations

    func addTask(title: String) throws {
        modelContext.insert(Task(title: title))
        try modelContext.save()
    }

    func setDone(_ isDone: Bool, forTaskWithID identifier: UUID) throws {
        guard let task = try? fetchTask(id: identifier) else { return }
        task.isDone = isDone
        try modelContext.save()
    }

    func delete(id: UUID) throws {
        guard let task = try? fetchTask(id: id) else { return }
        modelContext.delete(task)
        try modelContext.save()
    }

    // MARK: - Queries

    /// Runs the fetch on the actor's executor (off the main thread) and
    /// returns a Sendable value-type projection for the UI.
    func fetchItems(search: String, filter: TaskFilter) throws -> [TaskListItem] {
        var descriptor = FetchDescriptor<Task>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )

        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            // `#Predicate` is translated into a store-level query, not run
            // as Swift code; capturing the value-type `trimmedSearch` is safe.
            descriptor.predicate = #Predicate<Task> { task in
                task.title.contains(trimmedSearch)
            }
        }

        let tasks = try modelContext.fetch(descriptor)
        return tasks
            .filter { Self.matches($0, filter) }
            .map {
                TaskListItem(
                    id: $0.identifier,
                    title: $0.title,
                    isDone: $0.isDone,
                    createdAt: $0.createdAt
                )
            }
    }

    private func fetchTask(id: UUID) throws -> Task? {
        let descriptor = FetchDescriptor<Task>(
            predicate: #Predicate<Task> { task in
                task.identifier == id
            }
        )
        return try modelContext.fetch(descriptor).first
    }

    private static func matches(_ task: Task, _ filter: TaskFilter) -> Bool {
        switch filter {
        case .all: true
        case .active: !task.isDone
        case .completed: task.isDone
        }
    }
}