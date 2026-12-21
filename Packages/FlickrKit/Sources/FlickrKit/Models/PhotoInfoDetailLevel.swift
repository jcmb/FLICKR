import Foundation

/// Legacy decode-only detail levels from older builds. Info overlay is always full now.
enum PhotoInfoDetailLevel: Int, Codable, Sendable {
    case brief = 1
    case standard = 2
    case camera = 3
    case full = 4
}
