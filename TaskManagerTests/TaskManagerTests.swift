//
//  TaskManagerTests.swift
//  TaskManagerTests
//
//  Exercises the concurrency boundary end-to-end with an in-memory
//  store: repository actor <-> @MainActor view model, via `Sendable`
//  snapshots only. No `ModelContext` or `@Model` appears here.
//

import Foundation
import SwiftData
import Testing

@testable import TaskManager

struct TaskManagerTests {

    private func makeRepository() async throws -> TaskRepository {
        let schema = Schema([TaskItem.self])
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true
        )
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return TaskRepository(modelContainer: container)
    }

    @Test func repositoryStartsEmpty() async throws {
        let repository = try await makeRepository()
        #expect(try await repository.fetchTasks().isEmpty)
    }

    @Test func addThenFetchReturnsTaskNewestFirst() async throws {
        let repository = try await makeRepository()

        _ = try await repository.addTask(title: "First")
        let second = try await repository.addTask(title: "Second")

        let fetched = try await repository.fetchTasks()
        #expect(fetched.map(\.title) == ["Second", "First"])
        #expect(fetched.first?.id == second.id)
        #expect(fetched.allSatisfy { !$0.isCompleted })
    }

    @Test func toggleFlipsCompletionAndUnknownIDReturnsNil() async throws {
        let repository = try await makeRepository()
        let added = try await repository.addTask(title: "Toggle me")

        let toggled = try await repository.toggleTask(id: added.id)
        #expect(toggled?.isCompleted == true)

        let toggledBack = try await repository.toggleTask(id: added.id)
        #expect(toggledBack?.isCompleted == false)

        #expect(try await repository.toggleTask(id: UUID()) == nil)
    }

    @Test func deleteRemovesOnlyRequestedTasks() async throws {
        let repository = try await makeRepository()
        let keep = try await repository.addTask(title: "Keep")
        let drop = try await repository.addTask(title: "Drop")

        try await repository.deleteTasks(ids: [drop.id])

        #expect(try await repository.fetchTasks().map(\.id) == [keep.id])
    }

    @Test
    @MainActor
    func viewModelLoadsAddsTogglesAndDeletes() async throws {
        let repository = try await makeRepository()
        let viewModel = TaskListViewModel(repository: repository)

        await viewModel.load()
        #expect(viewModel.tasks.isEmpty)
        #expect(!viewModel.isLoading)

        await viewModel.addTask(title: "  Buy milk  ")
        #expect(viewModel.tasks.map(\.title) == ["Buy milk"]) // trimmed

        let id = try #require(viewModel.tasks.first?.id)
        await viewModel.toggleTask(id: id)
        #expect(viewModel.tasks.first?.isCompleted == true)

        await viewModel.deleteTasks(at: IndexSet(integer: 0))
        #expect(viewModel.tasks.isEmpty)

        // Blank titles are rejected without touching the repository.
        await viewModel.addTask(title: "   ")
        #expect(viewModel.tasks.isEmpty)
    }
}
