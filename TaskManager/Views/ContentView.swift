//
//  ContentView.swift
//  TaskManager
//
//  Pure view: no `@Query`, no `modelContext`. It owns its view model in
//  `@State` (created on the main actor from the injected, `Sendable`
//  repository) and kicks off the first background load with `.task`.
//  Every mutation is a fire-and-forget `Task { await viewModel.… }`;
//  results flow back through `@Observable` state.
//

import SwiftUI
import SwiftData

struct ContentView: View {
    @State private var viewModel: TaskListViewModel
    @State private var newTaskTitle = ""

    init(repository: TaskRepository) {
        _viewModel = State(initialValue: TaskListViewModel(repository: repository))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorMessage = viewModel.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.footnote)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.08))
                }

                if viewModel.isLoading && viewModel.tasks.isEmpty {
                    ProgressView("Loading tasks…")
                        .frame(maxHeight: .infinity)
                } else if viewModel.tasks.isEmpty {
                    ContentUnavailableView(
                        "No Tasks Yet",
                        systemImage: "checklist",
                        description: Text("Add your first task below.")
                    )
                } else {
                    List {
                        ForEach(viewModel.tasks) { task in
                            TaskRow(
                                task: task,
                                onToggle: {
                                    Task { await viewModel.toggleTask(id: task.id) }
                                }
                            )
                            .swipeActions(edge: .leading) {
                                Button {
                                    Task { await viewModel.toggleTask(id: task.id) }
                                } label: {
                                    Label(
                                        task.isCompleted ? "Reopen" : "Done",
                                        systemImage: "checkmark"
                                    )
                                }
                            }
                        }
                        .onDelete { offsets in
                            Task { await viewModel.deleteTasks(at: offsets) }
                        }
                    }
                    .refreshable {
                        await viewModel.load()
                    }
                }

                composer
            }
            .navigationTitle("Tasks")
        }
        .task {
            await viewModel.load()
        }
    }

    // MARK: - Composer

    private var composer: some View {
        HStack {
            TextField("New task…", text: $newTaskTitle)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .onSubmit(addTask)

            Button("Add", action: addTask)
                .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding()
    }

    private func addTask() {
        let title = newTaskTitle
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            await viewModel.addTask(title: title)
            newTaskTitle = ""
        }
    }
}

/// One row, driven entirely by a `Sendable` snapshot value.
private struct TaskRow: View {
    let task: TaskSnapshot
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(
                    systemName: task.isCompleted ? "checkmark.circle.fill" : "circle"
                )
                .foregroundStyle(task.isCompleted ? .green : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .strikethrough(task.isCompleted)
                        .foregroundStyle(task.isCompleted ? .secondary : .primary)

                    Text(task.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    // Preview-only: an in-memory container, force-unwrapped because
    // previews have no error surface. Never use `try!` in app code.
    ContentView(repository: makePreviewRepository())
}

/// Builds the repository for `#Preview` only (kept outside the preview
/// body so the `@ModelActor` construction happens in ordinary code).
private func makePreviewRepository() -> TaskRepository {
    let schema = Schema([TaskItem.self])
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    let container = try! ModelContainer(for: schema, configurations: [configuration])
    return TaskRepository(modelContainer: container)
}
