import Foundation
import SwiftData

/// The SwiftData model.
///
/// Note the design choice that keeps this app out of Sendable hell: `Task`
/// instances are *never* passed across isolation boundaries. The view model
/// and store communicate using `UUID` values (Sendable by construction),
/// and model objects only ever live inside the `@ModelActor`'s context.
@Model
final class Task {
    /// Stable identity used to reference a task across actors without
    /// sending the non-Sendable `Task` object itself over the boundary.
    @Attribute(.unique)
    var identifier: UUID

    var title: String
    var isDone: Bool
    var createdAt: Date

    init(
        identifier: UUID = UUID(),
        title: String,
        isDone: Bool = false,
        createdAt: Date = .now
    ) {
        self.identifier = identifier
        self.title = title
        self.isDone = isDone
        self.createdAt = createdAt
    }
}