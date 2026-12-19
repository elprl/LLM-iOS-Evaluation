import Foundation
import SwiftData

nonisolated protocol TaskStoreProtocol: Sendable {
    func fetchTasks() async throws -> [TaskItem]
    func addTask(title: String) async throws -> TaskItem
    func toggleCompletion(id: UUID) async throws -> TaskItem?
    func deleteTasks(ids: [UUID]) async throws
}

/// Runs every SwiftData fetch and write on a background serial executor.
/// Callers only ever send and receive `Sendable` values.
@ModelActor
actor TaskStore: TaskStoreProtocol {
    func fetchTasks() async throws -> [TaskItem] {
        // `SortDescriptor` needs a `Comparable` key, so sort by date in the fetch
        // and keep incomplete tasks first in memory on this actor.
        let descriptor = FetchDescriptor<TaskRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let records = try modelContext.fetch(descriptor)
        return records
            .map(snapshot(from:))
            .sorted { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted {
                    return !lhs.isCompleted
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    func addTask(title: String) async throws -> TaskItem {
        let record = TaskRecord(title: title)
        modelContext.insert(record)
        try modelContext.save()
        return snapshot(from: record)
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let record = try fetchRecord(id: id) else { return nil }
        record.isCompleted.toggle()
        try modelContext.save()
        return snapshot(from: record)
    }

    func deleteTasks(ids: [UUID]) async throws {
        for id in ids {
            if let record = try fetchRecord(id: id) {
                modelContext.delete(record)
            }
        }
        try modelContext.save()
    }

    private func fetchRecord(id: UUID) throws -> TaskRecord? {
        var descriptor = FetchDescriptor<TaskRecord>(
            predicate: #Predicate<TaskRecord> { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func snapshot(from record: TaskRecord) -> TaskItem {
        TaskItem(
            id: record.id,
            title: record.title,
            isCompleted: record.isCompleted,
            createdAt: record.createdAt
        )
    }
}
