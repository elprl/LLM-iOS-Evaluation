import Foundation

/// Immutable snapshot that is safe to pass from `TaskStore` to the main actor.
nonisolated struct TaskItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let isCompleted: Bool
    let createdAt: Date
}
