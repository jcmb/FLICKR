import Foundation

public struct FlickrAlbum: Codable, Equatable, Identifiable, Sendable {
    /// Staging album used by the uploader; filing elsewhere should clear this membership.
    public static let uploadInboxTitle = "Flicker Upload"
    /// Soft-delete holding album — photos filed here are set completely private.
    public static let toDeleteTitle = "To_Delete"

    public let id: String
    public var title: String
    public var photoCount: Int
    /// Flickr `date_update` (set contents last changed).
    public var dateUpdated: Date?
    /// Local app usage — bumped when the user adds a photo to this album.
    public var lastUsedAt: Date?

    public init(
        id: String,
        title: String,
        photoCount: Int = 0,
        dateUpdated: Date? = nil,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.photoCount = photoCount
        self.dateUpdated = dateUpdated
        self.lastUsedAt = lastUsedAt
    }

    public var isUploadInbox: Bool {
        Self.titlesMatchUploadInbox(title)
    }

    public var isToDelete: Bool {
        Self.titlesMatchToDelete(title)
    }

    /// Best available “recently used” signal for sorting.
    public var sortDate: Date {
        [lastUsedAt, dateUpdated].compactMap { $0 }.max() ?? .distantPast
    }

    public static func titlesMatchUploadInbox(_ title: String) -> Bool {
        title.compare(uploadInboxTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public static func titlesMatchToDelete(_ title: String) -> Bool {
        title.compare(toDeleteTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public static func titlesMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public static func recencyDescending(_ lhs: FlickrAlbum, _ rhs: FlickrAlbum) -> Bool {
        if lhs.sortDate != rhs.sortDate {
            return lhs.sortDate > rhs.sortDate
        }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }
}

/// An album (photoset) a photo belongs to.
public struct PhotoAlbumMembership: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public var isUploadInbox: Bool {
        FlickrAlbum.titlesMatchUploadInbox(title)
    }

    public var isToDelete: Bool {
        FlickrAlbum.titlesMatchToDelete(title)
    }
}

/// A Flickr tag with the id required by `flickr.photos.removeTag`.
public struct PhotoTag: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public var raw: String
    public var isMachineTag: Bool

    public init(id: String, raw: String, isMachineTag: Bool = false) {
        self.id = id
        self.raw = raw
        self.isMachineTag = isMachineTag
    }
}
