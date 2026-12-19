import Foundation
import SwiftData

/// Persistence model used only inside `TaskStore`.
/// `@Model` classes are tied to a `ModelContext` and must not cross actor boundaries.
/// `nonisolated` keeps this type usable from the background model actor when the
/// module defaults to Main Actor isolation.
@Model
nonisolated final class TaskRecord {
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
}
