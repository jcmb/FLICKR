import Foundation

/// Reserved for a later release. v1 always uses `.cut`.
public enum TransitionStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case cut
    case crossDissolve
    case fadeThroughBlack
    case slowPush
    case kenBurns
    case blurDissolve

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cut: return "Cut"
        case .crossDissolve: return "Cross-dissolve"
        case .fadeThroughBlack: return "Fade through black"
        case .slowPush: return "Slow push"
        case .kenBurns: return "Ken Burns"
        case .blurDissolve: return "Blur dissolve"
        }
    }

    /// v1 slideshow uses cut only; other styles are placeholders for a future update.
    public static let availableInV1: [TransitionStyle] = [.cut]
}
