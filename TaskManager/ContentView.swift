import SwiftUI

struct ContentView: View {
    @State private var viewModel = TaskListViewModel()
    @State private var retryCount = 0

    var body: some View {
        NavigationStack {
            Group {
                switch viewModel.state {
                case .loading:
                    ProgressView("Loading tasks…")
                case .loaded(let tasks) where tasks.isEmpty:
                    ContentUnavailableView("No tasks", systemImage: "checklist")
                case .loaded(let tasks):
                    List(tasks) { task in
                        Label {
                            Text(task.title)
                        } icon: {
                            Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(task.isCompleted ? Color.green : Color.secondary)
                        }
                        .accessibilityValue(task.isCompleted ? "Completed" : "Incomplete")
                    }
                    .refreshable { await viewModel.load() }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn’t load tasks", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { retryCount += 1 }
                    }
                }
            }
            .navigationTitle("Tasks")
            .task(id: retryCount) { await viewModel.load() }
        }
    }
}

#Preview {
    ContentView()
}
