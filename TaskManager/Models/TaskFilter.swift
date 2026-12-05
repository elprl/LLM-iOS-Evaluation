import Foundation

/// UI-facing filter state. Kept as a plain `Hashable` enum (a value type)
/// so it can cross isolation boundaries freely — no Sendable annotations needed.
enum TaskFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case active
    case completed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All"
        case .active: "Active"
        case .completed: "Completed"
        }
    }
}