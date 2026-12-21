import Foundation

/// How often a photo should appear in random playback.
/// ↑ raises up to 3 steps above normal; ↓ lowers to “less often”; another ↓ hides.
public enum PlaybackFrequency: Int, CaseIterable, Comparable, Codable, Sendable {
    case lessOften = -1
    case normal = 0
    case more = 1
    case more2 = 2
    case more3 = 3

    public static let `default` = PlaybackFrequency.normal

    public static func < (lhs: PlaybackFrequency, rhs: PlaybackFrequency) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Relative tickets in a weighted random playlist.
    public var weight: Int {
        switch self {
        case .lessOften: return 1
        case .normal: return 3
        case .more: return 6
        case .more2: return 12
        case .more3: return 24
        }
    }

    public var title: String {
        switch self {
        case .lessOften: return "Less often"
        case .normal: return "Normal"
        case .more: return "More often"
        case .more2: return "More often ×2"
        case .more3: return "More often ×3"
        }
    }

    public var summary: String {
        switch self {
        case .lessOften:
            return "Less often — ↓ hide · ↑ more"
        case .normal:
            return "Normal — ↑ more often · ↓ less often"
        case .more:
            return "More often (1/3) — ↑ / ↓"
        case .more2:
            return "More often (2/3) — ↑ / ↓"
        case .more3:
            return "Most often (3/3) — ↓ less"
        }
    }

    public func increased() -> PlaybackFrequency? {
        PlaybackFrequency(rawValue: rawValue + 1)
    }

    public enum DecreaseResult: Equatable, Sendable {
        case frequency(PlaybackFrequency)
        case hide
    }

    public func decreased() -> DecreaseResult {
        if self == .lessOften { return .hide }
        guard let next = PlaybackFrequency(rawValue: rawValue - 1) else { return .hide }
        return .frequency(next)
    }
}
