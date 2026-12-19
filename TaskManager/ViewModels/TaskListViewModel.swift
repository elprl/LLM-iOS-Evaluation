//
//  TaskListViewModel.swift
//  TaskManager
//
//  MVVM's "M/V" bridge. `@MainActor` + `@Observable`: all UI-facing state
//  lives on the main actor and only `Sendable` snapshots are ever stored,
//  so Observation-driven view updates need no locking or casts.
//
//  The view model never touches SwiftData. It `await`s the
//  `TaskRepository` actor (off-main) and patches its own value-type
//  array from whatever comes back.
//

import Foundation
import Observation

@MainActor
@Observable
final class TaskListViewModel {
    private(set) var tasks: [TaskSnapshot] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    /// Actor references are `Sendable`; exclude from observation so
    /// holding one doesn't invalidate views.
    @ObservationIgnored private let repository: TaskRepository

    /// Monotonic token: a newer `load()` supersedes any older, still
    /// in-flight one, whose result is then discarded instead of
    /// overwriting fresher data (or clearing `isLoading` early).
    @ObservationIgnored private var loadGeneration = 0

    init(repository: TaskRepository) {
        self.repository = repository
    }

    // MARK: - Loading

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

    // MARK: - Mutations

    func addTask(title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "A task needs a title."
            return
        }

        do {
            let snapshot = try await repository.addTask(title: trimmed)
            // Patch locally from the returned value — no refetch needed.
            tasks.append(snapshot)
            tasks.sort { $0.createdAt > $1.createdAt }
            errorMessage = nil
        } catch is CancellationError {
            // Leave state untouched.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleTask(id: UUID) async {
        do {
            guard let updated = try await repository.toggleTask(id: id),
                  let index = tasks.firstIndex(where: { $0.id == id }) else {
                return
            }
            tasks[index] = updated
            errorMessage = nil
        } catch is CancellationError {
            // Leave state untouched.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTasks(at offsets: IndexSet) async {
        // Capture Sendable ids BEFORE the first suspension point, from
        // value-type snapshots. Nothing non-Sendable is ever awaited over.
        let ids = offsets.compactMap { index in
            tasks.indices.contains(index) ? tasks[index].id : nil
        }
        guard !ids.isEmpty else { return }

        do {
            try await repository.deleteTasks(ids: ids)
            // Only drop rows after the actor confirms the save succeeded,
            // so a failure leaves the UI exactly as it was.
            tasks.removeAll { ids.contains($0.id) }
            errorMessage = nil
        } catch is CancellationError {
            // Leave state untouched.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
