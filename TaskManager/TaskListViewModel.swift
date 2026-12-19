import Foundation
import Observation

@MainActor
@Observable
final class TaskListViewModel {
    enum State {
        case loading
        case loaded([TaskSummary])
        case failed(String)
    }

    private(set) var state: State = .loading
    @ObservationIgnored private var store: TaskStore?

    init(store: TaskStore? = nil) {
        self.store = store
    }

    func load() async {
        if case .failed = state { state = .loading }
        do {
            let tasks = try await taskStore().fetchTasks()
            try Task.checkCancellation()
            state = .loaded(tasks)
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func taskStore() async throws -> TaskStore {
        if let store { return store }
        let store = try await TaskStore.open()
        self.store = store
        return store
    }
}
