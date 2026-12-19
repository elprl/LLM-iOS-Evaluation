import Foundation
import SwiftData
import Testing
@testable import TaskManager

@MainActor
struct TaskStoreTests {
    @Test func fetchReturnsInsertedTasksNewestFirstAmongOpenItems() async throws {
        let store = try makeStore()

        _ = try await store.addTask(title: "Older")
        try await Task.sleep(for: .milliseconds(20))
        let newer = try await store.addTask(title: "Newer")
        _ = try await store.toggleCompletion(id: newer.id)
        _ = try await store.addTask(title: "Open")

        let tasks = try await store.fetchTasks()

        #expect(tasks.map(\.title) == ["Open", "Older", "Newer"])
        #expect(tasks.map(\.isCompleted) == [false, false, true])
    }

    @Test func toggleAndDeleteUpdateTheStore() async throws {
        let store = try makeStore()
        let created = try await store.addTask(title: "Write tests")

        let toggled = try await store.toggleCompletion(id: created.id)
        #expect(toggled?.isCompleted == true)

        try await store.deleteTasks(ids: [created.id])
        let remaining = try await store.fetchTasks()
        #expect(remaining.isEmpty)
    }

    private func makeStore() throws -> TaskStore {
        let container = try ModelContainer(
            for: TaskRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return TaskStore(modelContainer: container)
    }
}

@MainActor
struct TaskListViewModelTests {
    @Test func loadTasksPublishesBackgroundFetchResults() async throws {
        let store = InMemoryTaskStore(tasks: [
            TaskItem(id: UUID(), title: "Ship build", isCompleted: false, createdAt: .now)
        ])
        let viewModel = TaskListViewModel(store: store)

        await viewModel.loadTasks()

        #expect(viewModel.tasks.map(\.title) == ["Ship build"])
        #expect(viewModel.isLoading == false)
        #expect(viewModel.errorMessage == nil)
    }

    @Test func addTaskClearsTheDraftAndReloads() async throws {
        let store = InMemoryTaskStore()
        let viewModel = TaskListViewModel(store: store)
        viewModel.newTaskTitle = "  Buy milk  "

        await viewModel.addTask()

        #expect(viewModel.newTaskTitle.isEmpty)
        #expect(viewModel.tasks.map(\.title) == ["Buy milk"])
    }
}

actor InMemoryTaskStore: TaskStoreProtocol {
    private var tasks: [TaskItem]

    init(tasks: [TaskItem] = []) {
        self.tasks = tasks
    }

    func fetchTasks() async throws -> [TaskItem] {
        tasks
    }

    func addTask(title: String) async throws -> TaskItem {
        let task = TaskItem(id: UUID(), title: title, isCompleted: false, createdAt: .now)
        tasks.insert(task, at: 0)
        return task
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let current = tasks[index]
        let updated = TaskItem(
            id: current.id,
            title: current.title,
            isCompleted: !current.isCompleted,
            createdAt: current.createdAt
        )
        tasks[index] = updated
        return updated
    }

    func deleteTasks(ids: [UUID]) async throws {
        tasks.removeAll { ids.contains($0.id) }
    }
}
