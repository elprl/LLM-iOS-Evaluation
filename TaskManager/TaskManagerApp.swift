//
//  TaskManagerApp.swift
//  TaskManager
//

import SwiftData
import SwiftUI

@main
struct TaskManagerApp: App {
    private let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try ModelContainer(for: TaskRecord.self)
        } catch {
            fatalError("Failed to initialize ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TaskListView(modelContainer: modelContainer)
        }
    }
}
