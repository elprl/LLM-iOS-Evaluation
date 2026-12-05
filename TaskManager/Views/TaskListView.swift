import SwiftUI
import SwiftData

struct TaskListView: View {
    @State private var viewModel: TaskListViewModel
    @State private var newTaskTitle = ""
    @State private var isAddingTask = false

    init(store: TaskStore) {
        _viewModel = State(initialValue: TaskListViewModel(store: store))
    }

    var body: some View {
        NavigationStack {
            taskList
                .navigationTitle("Tasks")
                .toolbar { toolbarContent }
                .sheet(isPresented: $isAddingTask) { addTaskSheet }
                .errorAlert(errorMessage: $viewModel.errorMessage)
                // Re-runs the background query (debounced) whenever the
                // search text or filter changes. `.task(id:)` cancels the
                // previous run automatically, so fast typing never piles
                // up fetches.
                .task(id: viewModel.queryKey) {
                    // Note: `Swift.Task` must be qualified here, because the
                    // module-local `Task` @Model class shadows the concurrency
                    // `Task` type inside files that use both.
                    try? await Swift.Task.sleep(for: .milliseconds(250))
                    guard !Swift.Task.isCancelled else { return }
                    await viewModel.load()
                }
        }
    }

    private var taskList: some View {
        List {
            ForEach(viewModel.items) { item in
                TaskRow(
                    item: item,
                    toggle: { Swift.Task { await viewModel.toggle(item) } }
                )
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        Swift.Task { await viewModel.delete(item) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .overlay {
            if viewModel.items.isEmpty {
                ContentUnavailableView {
                    Label("No Tasks", systemImage: "checklist")
                } description: {
                    Text("Add a task to get started.")
                }
            }
        }
        .searchable(text: $viewModel.searchText)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Picker("Filter", selection: $viewModel.filter) {
                ForEach(TaskFilter.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            .pickerStyle(.menu)
        }
        ToolbarItem {
            Button {
                isAddingTask = true
            } label: {
                Label("Add Task", systemImage: "plus")
            }
        }
    }

    private var addTaskSheet: some View {
        NavigationStack {
            TextField("Task title", text: $newTaskTitle)
                .textFieldStyle(.roundedBorder)
                .padding()
                .navigationTitle("New Task")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            let title = newTaskTitle
                            newTaskTitle = ""
                            isAddingTask = false
                            Swift.Task { await viewModel.addTask(title: title) }
                        }
                        .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            newTaskTitle = ""
                            isAddingTask = false
                        }
                    }
                }
        }
        .presentationDetents([.height(180)])
    }
}

private struct TaskRow: View {
    let item: TaskListItem
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.isDone ? .green : .secondary)
                Text(item.title)
                    .strikethrough(item.isDone)
                    .foregroundStyle(item.isDone ? .secondary : .primary)
            }
        }
        .accessibilityLabel(
            item.isDone
                ? "Mark \(item.title) as active"
                : "Mark \(item.title) as completed"
        )
    }
}

private extension View {
    /// Small helper so error alerts don't bloat the main view body.
    func errorAlert(errorMessage: Binding<String?>) -> some View {
        alert(
            "Something went wrong",
            isPresented: Binding(
                get: { errorMessage.wrappedValue != nil },
                set: { if !$0 { errorMessage.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage.wrappedValue = nil }
        } message: {
            Text(errorMessage.wrappedValue ?? "")
        }
    }
}

#Preview {
    TaskListView(store: TaskListView.previewStore)
}

private extension TaskListView {
    static var previewStore: TaskStore {
        let container = try! ModelContainer(
            for: Task.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return TaskStore(modelContainer: container)
    }
}