import Foundation
import SwiftData

@ModelActor
actor TaskStore {
    // The macro creates its ModelContext during initialization. Start off MainActor.
    @concurrent
    static func open(inMemory: Bool = false) async throws -> TaskStore {
        let configuration = ModelConfiguration("Tasks", isStoredInMemoryOnly: inMemory)
        let container = try ModelContainer(for: TaskItem.self, configurations: configuration)
        let store = TaskStore(modelContainer: container)
        try await store.seedIfEmpty()
        return store
    }

    func fetchTasks() throws -> [TaskSummary] {
        try Task.checkCancellation()
        let descriptor = FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.title)])
        return try modelContext.fetch(descriptor).map { item in
            TaskSummary(id: item.persistentModelID, title: item.title, isCompleted: item.isCompleted)
        }
    }

    private func seedIfEmpty() throws {
        guard try modelContext.fetchCount(FetchDescriptor<TaskItem>()) == 0 else { return }
        modelContext.insert(TaskItem(title: "Water the plants"))
        modelContext.insert(TaskItem(title: "Buy groceries", isCompleted: true))
        modelContext.insert(TaskItem(title: "Return library books"))
        try modelContext.save()
    }
}
