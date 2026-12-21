import Foundation

/// Privacy ceiling: include this level and less-restricted photos.
public enum PrivacyLevel: Int, Codable, CaseIterable, Sendable, Identifiable {
    case publicOnly = 1
    case friends = 2
    case family = 3
    case friendsAndFamily = 4
    case completelyPrivate = 5

    public static let `default`: PrivacyLevel = .friendsAndFamily

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .publicOnly: return "Public photos"
        case .friends: return "Private — friends"
        case .family: return "Private — family"
        case .friendsAndFamily: return "Private — friends & family"
        case .completelyPrivate: return "Completely private"
        }
    }

    /// Album title → photo visibility when filing into that album.
    /// Specials: `Family` → family, `Friends` → friends & family, any title containing
    /// `Private` / `To_Delete` → completely private, upload inbox → leave unchanged (`nil`).
    /// All other albums → public.
    public static func inferredFromAlbumTitle(_ title: String) -> PrivacyLevel? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if FlickrAlbum.titlesMatchUploadInbox(trimmed) {
            return nil
        }
        if FlickrAlbum.titlesMatchToDelete(trimmed) {
            return .completelyPrivate
        }
        let lower = trimmed.lowercased()
        switch lower {
        case "family": return .family
        case "friends": return .friendsAndFamily
        default:
            break
        }
        if lower.contains("private") {
            return .completelyPrivate
        }
        return .publicOnly
    }

    /// Whether a photo with Flickr visibility flags passes this ceiling.
    public func allows(isPublic: Bool, isFriend: Bool, isFamily: Bool) -> Bool {
        if isPublic { return true }
        switch self {
        case .publicOnly:
            return false
        case .friends:
            return isFriend && !isFamily
        case .family:
            return isFamily && !isFriend
        case .friendsAndFamily:
            // Everything except completely private (no friend, no family, not public).
            return isFriend || isFamily
        case .completelyPrivate:
            return true
        }
    }

    /// Exact visibility match (not a ceiling).
    public func matchesExactly(isPublic: Bool, isFriend: Bool, isFamily: Bool) -> Bool {
        switch self {
        case .publicOnly:
            return isPublic
        case .friends:
            return !isPublic && isFriend && !isFamily
        case .family:
            return !isPublic && !isFriend && isFamily
        case .friendsAndFamily:
            return !isPublic && isFriend && isFamily
        case .completelyPrivate:
            return !isPublic && !isFriend && !isFamily
        }
    }

    /// Flags to send to `flickr.photos.setPerms` for this level.
    public var visibilityFlags: (isPublic: Bool, isFriend: Bool, isFamily: Bool) {
        switch self {
        case .publicOnly:
            return (true, false, false)
        case .friends:
            return (false, true, false)
        case .family:
            return (false, false, true)
        case .friendsAndFamily:
            return (false, true, true)
        case .completelyPrivate:
            return (false, false, false)
        }
    }
}
