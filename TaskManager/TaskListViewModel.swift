import Foundation
import Observation
import SwiftData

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
