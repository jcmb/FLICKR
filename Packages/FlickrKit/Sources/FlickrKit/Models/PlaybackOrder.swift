import Foundation

public enum PlaybackOrder: String, Codable, CaseIterable, Sendable, Identifiable {
    case newestFirst
    case oldestFirst
    case random
    case albumOrder

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newestFirst: return "Newest first"
        case .oldestFirst: return "Oldest first"
        case .random: return "Random"
        case .albumOrder: return "Album order"
        }
    }
}
