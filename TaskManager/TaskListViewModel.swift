//
//  TaskListViewModel.swift
//  TaskManager
//

import Foundation
import Observation
import SwiftData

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
