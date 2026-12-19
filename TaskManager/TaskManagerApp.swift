//
//  TaskManagerApp.swift
//  TaskManager
//
//  Composition root. Builds the `ModelContainer` once and wraps it in a
//  `TaskRepository` (`@ModelActor`) — the single owner of all SwiftData
//  access. No `.modelContainer(...)` on the scene: nothing in the UI
//  layer holds a `ModelContext`, so nothing can leak a non-`Sendable`
//  `@Model` onto the main actor.
//

import SwiftUI
import SwiftData

@main
struct TaskManagerApp: App {
    private let taskRepository: TaskRepository

    init() {
        do {
            let schema = Schema([TaskItem.self])
            let configuration = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: false
            )
            let container = try ModelContainer(for: schema, configurations: [configuration])
            taskRepository = TaskRepository(modelContainer: container)
        } catch {
            fatalError("Could not create TaskRepository: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(repository: taskRepository)
        }
    }
}
