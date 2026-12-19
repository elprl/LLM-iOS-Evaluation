//
//  TaskItem.swift
//  TaskManager
//

import Foundation

/// Immutable, `Sendable` snapshot safe to pass from `@ModelActor` to `@MainActor`.
nonisolated struct TaskItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let isCompleted: Bool
    let createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        isCompleted: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.createdAt = createdAt
    }

    init(record: TaskRecord) {
        self.id = record.id
        self.title = record.title
        self.isCompleted = record.isCompleted
        self.createdAt = record.createdAt
    }
}
