import SwiftUI
import SwiftData

@main
struct TaskManagerApp: App {
    private let modelContainer: ModelContainer
    private let taskStore: TaskStore

    init() {
        do {
            modelContainer = try ModelContainer(for: Task.self)
            // The @ModelActor-generated initializer creates the store's own
            // ModelContext, confined to the actor. Every read and write in
            // the app flows through it via await/async.
            taskStore = TaskStore(modelContainer: modelContainer)
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TaskListView(store: taskStore)
        }
        .modelContainer(modelContainer)
    }
}