import SwiftData

nonisolated struct TaskSummary: Identifiable, Sendable, Equatable {
    let id: PersistentIdentifier
    let title: String
    let isCompleted: Bool
}
