//
//  TaskStore.swift
//  TaskManager
//

import Foundation
import SwiftData

nonisolated protocol TaskStoreProtocol: Sendable {
    func fetchTasks(matching searchText: String) async throws -> [TaskItem]
    func addTask(title: String) async throws -> TaskItem
    func toggleCompletion(id: UUID) async throws -> TaskItem?
    func deleteTasks(ids: [UUID]) async throws
}

/// Executes all SwiftData queries and writes on a background serial executor.
@ModelActor
actor TaskStore: TaskStoreProtocol {

    func fetchTasks(matching searchText: String = "") async throws -> [TaskItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        var predicate: Predicate<TaskRecord>?
        if !trimmed.isEmpty {
            predicate = #Predicate<TaskRecord> { record in
                record.title.localizedStandardContains(trimmed)
            }
        }

        let descriptor = FetchDescriptor<TaskRecord>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )

        let records = try modelContext.fetch(descriptor)

        // Convert to Sendable `TaskItem` and sort incomplete-first on this background actor.
        return records
            .map(TaskItem.init(record:))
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
        return TaskItem(record: record)
    }

    func toggleCompletion(id: UUID) async throws -> TaskItem? {
        guard let record = try fetchRecord(id: id) else { return nil }
        record.isCompleted.toggle()
        try modelContext.save()
        return TaskItem(record: record)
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
}
