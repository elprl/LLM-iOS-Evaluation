import SwiftData
import SwiftUI

struct TaskListView: View {
    @State private var viewModel: TaskListViewModel

    init(modelContainer: ModelContainer) {
        _viewModel = State(initialValue: TaskListViewModel(modelContainer: modelContainer))
    }

    init(viewModel: TaskListViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        NavigationStack {
            List {
                AddTaskBar(
                    title: $viewModel.newTaskTitle,
                    canAddTask: viewModel.canAddTask,
                    onAdd: { Task { await viewModel.addTask() } }
                )
                TaskListContent(
                    tasks: viewModel.tasks,
                    isLoading: viewModel.isLoading,
                    onToggle: { task in
                        Task { await viewModel.toggleCompletion(for: task) }
                    },
                    onDelete: { offsets in
                        Task { await viewModel.deleteTasks(at: offsets) }
                    }
                )
            }
            .navigationTitle("Tasks")
            .refreshable {
                await viewModel.loadTasks()
            }
            .task {
                await viewModel.loadTasks()
            }
            .alert(
                "Something Went Wrong",
                isPresented: $viewModel.isErrorPresented
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }
}

struct AddTaskBar: View {
    @Binding var title: String
    let canAddTask: Bool
    let onAdd: () -> Void
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        Section {
            HStack {
                TextField("New task", text: $title)
                    .submitLabel(.done)
                    .focused($isTitleFocused)
                    .onSubmit(addTask)
                    .accessibilityLabel("New task title")

                Button(action: addTask) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                }
                .disabled(!canAddTask)
                .accessibilityLabel("Add task")
            }
        }
    }

    private func addTask() {
        onAdd()
        isTitleFocused = false
    }
}

struct TaskListContent: View {
    let tasks: [TaskItem]
    let isLoading: Bool
    let onToggle: (TaskItem) -> Void
    let onDelete: (IndexSet) -> Void

    var body: some View {
        if isLoading && tasks.isEmpty {
            Section {
                ProgressView("Loading tasks")
                    .frame(maxWidth: .infinity)
            }
        } else if tasks.isEmpty {
            ContentUnavailableView(
                "No Tasks",
                systemImage: "checklist",
                description: Text("Add your first task above.")
            )
        } else {
            Section {
                ForEach(tasks) { task in
                    TaskRowView(task: task) {
                        onToggle(task)
                    }
                }
                .onDelete(perform: onDelete)
            }
        }
    }
}

struct TaskRowView: View {
    let task: TaskItem
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.isCompleted ? Color.green : Color.secondary)
                    .font(.title3)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .strikethrough(task.isCompleted)
                        .foregroundStyle(task.isCompleted ? Color.secondary : Color.primary)

                    Text(task.createdAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(task.title)
        .accessibilityValue(task.isCompleted ? "Completed" : "Not completed")
        .accessibilityHint("Toggles completion")
        .accessibilityAddTraits(task.isCompleted ? [.isSelected] : [])
    }
}

#Preview {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    if let container = try? ModelContainer(for: TaskRecord.self, configurations: configuration) {
        TaskListView(modelContainer: container)
    } else {
        ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle")
    }
}
