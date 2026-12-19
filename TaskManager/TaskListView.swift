//
//  TaskListView.swift
//  TaskManager
//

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
        NavigationStack {
            List {
                addTaskSection
                tasksSection
            }
            .navigationTitle("Tasks")
            .searchable(text: $viewModel.searchText, prompt: "Search tasks")
            .refreshable {
                await viewModel.loadTasks()
            }
            .task(id: viewModel.searchText) {
                await viewModel.loadTasks()
            }
            .alert(
                "Something Went Wrong",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    private var addTaskSection: some View {
        Section {
            HStack {
                TextField("New task…", text: $viewModel.newTaskTitle)
                    .submitLabel(.done)
                    .onSubmit {
                        Task { await viewModel.addTask() }
                    }

                Button {
                    Task { await viewModel.addTask() }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                }
                .disabled(
                    viewModel.newTaskTitle
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                )
                .accessibilityLabel("Add task")
            }
        }
    }

    @ViewBuilder
    private var tasksSection: some View {
        if viewModel.isLoading && viewModel.tasks.isEmpty {
            Section {
                ProgressView("Loading tasks…")
                    .frame(maxWidth: .infinity)
            }
        } else if viewModel.tasks.isEmpty {
            ContentUnavailableView(
                viewModel.searchText.isEmpty ? "No Tasks" : "No Matching Tasks",
                systemImage: "checklist",
                description: Text(
                    viewModel.searchText.isEmpty
                        ? "Add your first task above."
                        : "Try a different search term."
                )
            )
        } else {
            Section {
                ForEach(viewModel.tasks) { task in
                    TaskRowView(task: task) {
                        Task { await viewModel.toggleCompletion(for: task) }
                    }
                }
                .onDelete { offsets in
                    Task { await viewModel.deleteTasks(at: offsets) }
                }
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
                    .foregroundStyle(task.isCompleted ? .green : .secondary)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .strikethrough(task.isCompleted)
                        .foregroundStyle(task.isCompleted ? .secondary : .primary)

                    Text(task.createdAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    let config = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try! ModelContainer(for: TaskRecord.self, configurations: config)
    TaskListView(modelContainer: container)
}
