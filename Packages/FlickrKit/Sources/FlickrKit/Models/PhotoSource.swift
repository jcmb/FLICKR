import Foundation

public enum PhotoSource: Codable, Equatable, Hashable, Sendable {
    case photostream
    case album(id: String, title: String)

    public var displayName: String {
        switch self {
        case .photostream: return "Photostream"
        case .album(_, let title): return title
        }
    }

    /// Staging “Flicker Upload” inbox — not a slideshow library source.
    public var isUploadInbox: Bool {
        if case .album(_, let title) = self {
            return FlickrAlbum.titlesMatchUploadInbox(title)
        }
        return false
    }
}
