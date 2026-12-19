//
//  TaskRepository.swift
//  TaskManager
//
//  All SwiftData work — fetching, inserting, mutating, saving — happens
//  here, on the actor's own executor, never on the main thread and never
//  through a `ModelContext` owned by a view. `@ModelActor` gives you the
//  isolated `modelContext` for free and makes the type itself `Sendable`,
//  so the view model can hold it safely.
//
//  Rule that keeps this sendability-clean: no `@Model` instance ever
//  leaves this file. Methods take plain inputs (`String`, `UUID`) and
//  return `TaskSnapshot` values.
//

import Foundation
import SwiftData

@ModelActor
actor TaskRepository {

    /// Fetches every task, newest first. Runs off the main actor.
    func fetchTasks() async throws -> [TaskSnapshot] {
        let descriptor = FetchDescriptor<TaskItem>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor).map { $0.snapshot() }
    }

    /// Inserts a new task and returns its snapshot.
    func addTask(title: String) async throws -> TaskSnapshot {
        let task = TaskItem(title: title)
        modelContext.insert(task)
        try modelContext.save()
        return task.snapshot()
    }

    /// Flips `isCompleted` for the task with `id`.
    /// Returns `nil` if no such task exists (e.g. already deleted).
    func toggleTask(id: UUID) async throws -> TaskSnapshot? {
        // Capture the id in a local first so `#Predicate` captures a
        // plain value rather than relying on closure semantics.
        let targetID = id
        let descriptor = FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.id == targetID }
        )
        guard let task = try modelContext.fetch(descriptor).first else {
            return nil
        }
        task.isCompleted.toggle()
        try modelContext.save()
        return task.snapshot()
    }

    /// Deletes every task whose `id` is in `ids`, then saves once.
    func deleteTasks(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }

        for id in ids {
            let targetID = id
            let descriptor = FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.id == targetID }
            )
            if let task = try modelContext.fetch(descriptor).first {
                modelContext.delete(task)
            }
        }
        try modelContext.save()
    }
}
