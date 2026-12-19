//
//  TaskManagerTests.swift
//  TaskManagerTests
//

import Foundation
import SwiftData
import Testing
@testable import TaskManager

// MARK: - TaskStore (@ModelActor) Tests

@Suite("TaskStore Background Persistence Tests")
struct TaskStoreTests {

    private func makeInMemoryStore() async throws -> TaskStore {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TaskRecord.self, configurations: config)
        return await Task.detached(priority: .userInitiated) {
            TaskStore(modelContainer: container)
        }.value
    }

    @Test("Adding and fetching tasks returns Sendable items sorted incomplete-first")
    func addAndFetchSorting() async throws {
        let store = try await makeInMemoryStore()

        let first = try await store.addTask(title: "First task")
        try await Task.sleep(for: .milliseconds(5))
        let second = try await store.addTask(title: "Second task")

        // Complete the newer task so it should move below the incomplete one
        let toggled = try await store.toggleCompletion(id: second.id)
        #expect(toggled?.isCompleted == true)

        let tasks = try await store.fetchTasks()
        #expect(tasks.count == 2)
        #expect(tasks[0].id == first.id)
        #expect(tasks[0].isCompleted == false)
        #expect(tasks[1].id == second.id)
        #expect(tasks[1].isCompleted == true)
    }

    @Test("Search query filters case-insensitively and trims whitespace")
    func searchFiltering() async throws {
        let store = try await makeInMemoryStore()

        _ = try await store.addTask(title: "Buy Groceries")
        _ = try await store.addTask(title: "Write Swift 6 tests")
        _ = try await store.addTask(title: "Walk the dog")

        let swiftMatches = try await store.fetchTasks(matching: "  swift  ")
        #expect(swiftMatches.count == 1)
        #expect(swiftMatches.first?.title == "Write Swift 6 tests")

        let allTasks = try await store.fetchTasks(matching: "   ")
        #expect(allTasks.count == 3)
    }

    @Test("Deleting tasks removes only requested IDs and ignores unknown IDs")
    func deleteTasks() async throws {
        let store = try await makeInMemoryStore()

        let keep = try await store.addTask(title: "Keep me")
        let remove = try await store.addTask(title: "Delete me")

        try await store.deleteTasks(ids: [remove.id, UUID()])

        let remaining = try await store.fetchTasks()
        #expect(remaining.map(\.id) == [keep.id])
    }

    @Test("Toggling a nonexistent task returns nil without throwing")
    func toggleUnknownIDReturnsNil() async throws {
        let store = try await makeInMemoryStore()

        let result = try await store.toggleCompletion(id: UUID())
        #expect(result == nil)
    }
}

// MARK: - Mock Store for ViewModel Unit Tests

private enum MockStoreError: LocalizedError {
    case writeFailed

    var errorDescription: String? {
        "Simulated store failure"
    }
}

private actor MockTaskStore: TaskStoreProtocol {
    private var storage: [TaskItem]
    private var shouldFailOnAdd = false

    init(initialTasks: [TaskItem] = []) {
        self.storage = initialTasks
    }

    func setShouldFailOnAdd(_ shouldFail: Bool) {
        shouldFailOnAdd = shouldFail
    }

    func fetchTasks(matching searchText: String) async throws -> [TaskItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? storage
            : storage.filter { $0.title.localizedStandardContains(trimmed) }

        return filtered.sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted {
                return !lhs.isCompleted
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    func addTask(title: String) async throws -> TaskItem {
        if shouldFailOnAdd {
            throw MockStoreError.writeFailed
        }
        let item = TaskItem(title: title)
        storage.append(item)
        return item
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let index = storage.firstIndex(where: { $0.id == id }) else { return nil }
        let existing = storage[index]
        let updated = TaskItem(
            id: existing.id,
            title: existing.title,
            isCompleted: !existing.isCompleted,
            createdAt: existing.createdAt
        )
        storage[index] = updated
        return updated
    }

    func deleteTasks(ids: [UUID]) async throws {
        let idSet = Set(ids)
        storage.removeAll { idSet.contains($0.id) }
    }
}

// MARK: - TaskListViewModel Tests

@Suite("TaskListViewModel Tests")
@MainActor
struct TaskListViewModelTests {

    @Test("loadTasks fetches items and clears loading flag")
    func loadTasks() async {
        let seeded = TaskItem(title: "Seeded task")
        let mockStore = MockTaskStore(initialTasks: [seeded])
        let viewModel = TaskListViewModel(store: mockStore)

        await viewModel.loadTasks()

        #expect(viewModel.isLoading == false)
        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.tasks == [seeded])
    }

    @Test("addTask trims title, persists item, and clears input field")
    func addTaskSuccess() async {
        let mockStore = MockTaskStore()
        let viewModel = TaskListViewModel(store: mockStore)
        viewModel.newTaskTitle = "   Ship Swift 6 app   "

        await viewModel.addTask()

        #expect(viewModel.newTaskTitle.isEmpty)
        #expect(viewModel.tasks.count == 1)
        #expect(viewModel.tasks.first?.title == "Ship Swift 6 app")
    }

    @Test("addTask ignores whitespace-only input")
    func addTaskIgnoresBlankInput() async {
        let mockStore = MockTaskStore()
        let viewModel = TaskListViewModel(store: mockStore)
        viewModel.newTaskTitle = "   \n  "

        await viewModel.addTask()

        #expect(viewModel.tasks.isEmpty)
    }

    @Test("addTask restores input and sets errorMessage when store throws")
    func addTaskFailureRestoresInput() async {
        let mockStore = MockTaskStore()
        await mockStore.setShouldFailOnAdd(true)
        let viewModel = TaskListViewModel(store: mockStore)
        viewModel.newTaskTitle = "Important task"

        await viewModel.addTask()

        #expect(viewModel.newTaskTitle == "Important task")
        #expect(viewModel.errorMessage == "Simulated store failure")
        #expect(viewModel.tasks.isEmpty)
    }

    @Test("toggleCompletion and deleteTasks update ViewModel state")
    func toggleAndDelete() async {
        let mockStore = MockTaskStore()
        let viewModel = TaskListViewModel(store: mockStore)

        viewModel.newTaskTitle = "Task A"
        await viewModel.addTask()

        let task = try! #require(viewModel.tasks.first)
        await viewModel.toggleCompletion(for: task)
        #expect(viewModel.tasks.first?.isCompleted == true)

        await viewModel.deleteTasks(at: IndexSet(integer: 0))
        #expect(viewModel.tasks.isEmpty)
    }

    @Test("End-to-end ViewModel integration with in-memory SwiftData ModelContainer")
    func endToEndSwiftDataIntegration() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TaskRecord.self, configurations: config)
        let viewModel = TaskListViewModel(modelContainer: container)

        viewModel.newTaskTitle = "Persist in background"
        await viewModel.addTask()

        #expect(viewModel.tasks.count == 1)
        #expect(viewModel.tasks.first?.title == "Persist in background")

        let freshViewModel = TaskListViewModel(modelContainer: container)
        await freshViewModel.loadTasks()
        #expect(freshViewModel.tasks.count == 1)
        #expect(freshViewModel.tasks.first?.title == "Persist in background")
    }
}
