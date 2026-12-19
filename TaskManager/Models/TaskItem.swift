//
//  TaskItem.swift
//  TaskManager
//
//  The persisted model. `@Model` types are NOT `Sendable` and must never
//  cross an actor boundary — they stay confined to the `TaskRepository`'s
//  `ModelContext`. Everything outside the repository sees only
//  `TaskSnapshot`, a plain value type.
//

import Foundation
import SwiftData

@Model
final class TaskItem {
    @Attribute(.unique) var id: UUID
    var title: String
    var isCompleted: Bool
    var createdAt: Date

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

    /// Sendable value-type copy, safe to hand to the view model / UI.
    func snapshot() -> TaskSnapshot {
        TaskSnapshot(
            id: id,
            title: title,
            isCompleted: isCompleted,
            createdAt: createdAt
        )
    }
}
