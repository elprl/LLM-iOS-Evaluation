import Foundation

/// A plain value-type projection of a `Task`, used for everything that
/// crosses an isolation boundary (actor -> main actor -> SwiftUI).
///
/// Value types are cheap to send and are `Sendable` without any annotation,
/// which is the key trick for avoiding Sendable hell with SwiftData: the
/// non-Sendable `@Model` objects never leave the `@ModelActor`.
struct TaskListItem: Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var isDone: Bool
    var createdAt: Date
}