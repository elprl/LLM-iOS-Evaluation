import Foundation
import Testing
@testable import TaskManager

@MainActor
struct TaskManagerTests {
    @Test func storeRunsOffMainThread() async throws {
        let store = try await TaskStore.open(inMemory: true)
        let onMainThread = await store.isRunningOnMainThread()
        #expect(!onMainThread)
    }

    @Test func fetchReturnsSortedSnapshotsWithStableIDs() async throws {
        let store = try await TaskStore.open(inMemory: true)
        let tasks = try await store.fetchTasks()
        let refreshed = try await store.fetchTasks()

        #expect(tasks.map(\.title) == ["Buy groceries", "Return library books", "Water the plants"])
        #expect(tasks.map(\.isCompleted) == [true, false, false])
        #expect(Set(tasks.map(\.id)).count == tasks.count)
        #expect(refreshed == tasks)
    }

    @Test func cancelledLoadCanBeRetried() async throws {
        let store = try await TaskStore.open(inMemory: true)
        let viewModel = TaskListViewModel(store: store)
        let load = Task { await viewModel.load() }
        load.cancel()
        await load.value

        guard case .loading = viewModel.state else {
            Issue.record("A cancelled load should not publish a result or error")
            return
        }

        await viewModel.load()
        guard case .loaded(let tasks) = viewModel.state else {
            Issue.record("Expected tasks after retrying")
            return
        }
        let expected = try await store.fetchTasks()
        #expect(tasks == expected)
    }
}

private extension TaskStore {
    func isRunningOnMainThread() -> Bool {
        Thread.isMainThread
    }
}
