//
//  TaskSnapshot.swift
//  TaskManager
//
//  The ONLY representation of a task that leaves the background actor.
//  A struct (value type) + `Sendable` means it can be passed from
//  `TaskRepository` to the `@MainActor` view model with no isolation
//  casts, no `nonisolated(unsafe)`, and no risk of mutating shared state.
//

import Foundation

struct TaskSnapshot: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var isCompleted: Bool
    var createdAt: Date
}
