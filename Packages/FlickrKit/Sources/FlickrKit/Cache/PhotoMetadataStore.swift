import Foundation

public actor PhotoMetadataStore {
    private var photosByID: [String: FlickrPhoto]
    private var albums: [FlickrAlbum]
    private var syncCursor: SyncCursor
    private var hiddenIDs: Set<String>
    /// Flickr photoset order per album id (from the last complete `getPhotos` walk).
    private var albumPhotoOrders: [String: [String]]
    private let fileURL: URL
    private let albumsURL: URL
    private let cursorURL: URL
    private let hiddenURL: URL
    private let albumOrdersURL: URL

    public struct SyncCursor: Codable, Sendable {
        public var photostreamPage: Int
        public var albumPage: Int
        public var albumPhotoPage: Int
        public var activeAlbumId: String?
        public var albumsListFetched: Bool
        /// Photo IDs observed while walking the active album’s photoset (cleared each full pass).
        public var albumSyncMemberIDs: [String]

        public static let initial = SyncCursor(
            photostreamPage: 1,
            albumPage: 1,
            albumPhotoPage: 1,
            activeAlbumId: nil,
            albumsListFetched: false,
            albumSyncMemberIDs: []
        )

        enum CodingKeys: String, CodingKey {
            case photostreamPage, albumPage, albumPhotoPage, activeAlbumId, albumsListFetched
            case albumSyncMemberIDs
        }

        public init(
            photostreamPage: Int,
            albumPage: Int,
            albumPhotoPage: Int,
            activeAlbumId: String?,
            albumsListFetched: Bool,
            albumSyncMemberIDs: [String] = []
        ) {
            self.photostreamPage = photostreamPage
            self.albumPage = albumPage
            self.albumPhotoPage = albumPhotoPage
            self.activeAlbumId = activeAlbumId
            self.albumsListFetched = albumsListFetched
            self.albumSyncMemberIDs = albumSyncMemberIDs
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            photostreamPage = try c.decodeIfPresent(Int.self, forKey: .photostreamPage) ?? 1
            albumPage = try c.decodeIfPresent(Int.self, forKey: .albumPage) ?? 1
            albumPhotoPage = try c.decodeIfPresent(Int.self, forKey: .albumPhotoPage) ?? 1
            activeAlbumId = try c.decodeIfPresent(String.self, forKey: .activeAlbumId)
            albumsListFetched = try c.decodeIfPresent(Bool.self, forKey: .albumsListFetched) ?? false
            albumSyncMemberIDs = try c.decodeIfPresent([String].self, forKey: .albumSyncMemberIDs) ?? []
        }
    }

    private init(
        fileURL: URL,
        albumsURL: URL,
        cursorURL: URL,
        hiddenURL: URL,
        albumOrdersURL: URL,
        photos: [FlickrPhoto],
        albums: [FlickrAlbum],
        cursor: SyncCursor,
        hiddenIDs: Set<String>,
        albumPhotoOrders: [String: [String]]
    ) {
        self.fileURL = fileURL
        self.albumsURL = albumsURL
        self.cursorURL = cursorURL
        self.hiddenURL = hiddenURL
        self.albumOrdersURL = albumOrdersURL
        self.photosByID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        self.albums = albums
        self.syncCursor = cursor
        self.hiddenIDs = hiddenIDs
        self.albumPhotoOrders = albumPhotoOrders
    }

    public static func open(directory: URL) throws -> PhotoMetadataStore {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("photos.json")
        let albumsURL = directory.appendingPathComponent("albums.json")
        let cursorURL = directory.appendingPathComponent("sync-cursor.json")
        let hiddenURL = directory.appendingPathComponent("hidden.json")
        let albumOrdersURL = directory.appendingPathComponent("album-orders.json")

        var photos: [FlickrPhoto] = []
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([FlickrPhoto].self, from: data) {
            photos = decoded
        }
        var albums: [FlickrAlbum] = []
        if let data = try? Data(contentsOf: albumsURL),
           let decoded = try? JSONDecoder().decode([FlickrAlbum].self, from: data) {
            albums = decoded
        }
        var cursor = SyncCursor.initial
        if let data = try? Data(contentsOf: cursorURL),
           let decoded = try? JSONDecoder().decode(SyncCursor.self, from: data) {
            cursor = decoded
        }
        var hiddenIDs = Set<String>()
        if let data = try? Data(contentsOf: hiddenURL),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            hiddenIDs = Set(decoded)
        }
        var albumPhotoOrders: [String: [String]] = [:]
        if let data = try? Data(contentsOf: albumOrdersURL),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            albumPhotoOrders = decoded
        }

        return PhotoMetadataStore(
            fileURL: fileURL,
            albumsURL: albumsURL,
            cursorURL: cursorURL,
            hiddenURL: hiddenURL,
            albumOrdersURL: albumOrdersURL,
            photos: photos,
            albums: albums,
            cursor: cursor,
            hiddenIDs: hiddenIDs,
            albumPhotoOrders: albumPhotoOrders
        )
    }

    public func allPhotos() -> [FlickrPhoto] {
        Array(photosByID.values)
    }

    public func photo(id: String) -> FlickrPhoto? {
        photosByID[id]
    }

    public func eligiblePhotos(
        level: PrivacyLevel,
        source: PhotoSource,
        exactPrivacyMatch: Bool = false,
        notInAlbumOnly: Bool = false
    ) -> [FlickrPhoto] {
        let all = Array(photosByID.values)
        let scoped: [FlickrPhoto]
        switch source {
        case .photostream:
            scoped = all.filter(\.inPhotostream)
        case .album(let id, _):
            scoped = all.filter { $0.belongsToAlbum(id: id) }
        }
        var visible = scoped.filter { !hiddenIDs.contains($0.id) }
        // Soft-deleted photos stay on Flickr but leave the slideshow.
        visible = visible.filter { photo in
            !photo.albumMemberships.contains(where: \.isToDelete)
                && !(photo.albumTitle.map(FlickrAlbum.titlesMatchToDelete) ?? false)
        }
        if notInAlbumOnly {
            // Exclude anything already known to be in an album. Unknown membership is allowed
            // and confirmed when the slide is shown / via backfill (contexts only — no EXIF).
            visible = visible.filter { !$0.isInAnyAlbum }
        }
        return PrivacyFilter.eligible(visible, level: level, exact: exactPrivacyMatch)
    }

    public func upsert(_ photos: [FlickrPhoto]) throws {
        for photo in photos {
            if var existing = photosByID[photo.id] {
                existing.mergeDetails(from: photo)
                existing.localFileName = photo.localFileName ?? existing.localFileName
                existing.lastSeen = existing.lastSeen ?? photo.lastSeen
                existing.inPhotostream = existing.inPhotostream || photo.inPhotostream
                // Photoset pages carry the authoritative order for that album only —
                // never overwrite another album’s position via the shared albumIndex field.
                if let syncedAlbumId = photo.albumId, let syncedIndex = photo.albumIndex {
                    existing.setAlbumPosition(
                        syncedIndex,
                        for: syncedAlbumId,
                        title: photo.albumTitle
                    )
                } else if existing.albumId == nil {
                    existing.albumId = photo.albumId
                    existing.albumIndex = photo.albumIndex ?? existing.albumIndex
                    existing.albumTitle = photo.albumTitle ?? existing.albumTitle
                }
                if !photo.albumMemberships.isEmpty {
                    existing.mergeAlbumMemberships(photo.albumMemberships)
                } else if let albumId = photo.albumId {
                    existing.mergeAlbumMemberships([
                        PhotoAlbumMembership(id: albumId, title: photo.albumTitle ?? existing.albumTitle ?? "")
                    ])
                }
                // List privacy flags should refresh from Flickr.
                existing.isPublic = photo.isPublic
                existing.isFriend = photo.isFriend
                existing.isFamily = photo.isFamily
                if !photo.title.isEmpty {
                    existing.title = photo.title
                }
                // Keep local-only preferences across Flickr list sync / cache file eviction.
                if existing.playbackFrequency == nil {
                    existing.playbackFrequency = photo.playbackFrequency
                }
                if existing.placeName == nil {
                    existing.placeName = photo.placeName
                    existing.placeNameCoordinateKey = photo.placeNameCoordinateKey
                }
                photosByID[photo.id] = existing
            } else {
                photosByID[photo.id] = photo
            }
        }
        try persistPhotos()
    }

    public func setPlaybackFrequency(photoID: String, frequency: PlaybackFrequency) throws {
        guard var photo = photosByID[photoID] else { return }
        photo.playbackFrequency = frequency
        photosByID[photoID] = photo
        try persistPhotos()
    }

    public func replacePhoto(_ photo: FlickrPhoto) throws {
        photosByID[photo.id] = photo
        try persistPhotos()
    }

    /// After a full photoset enumeration, drop `albumId` from photos that were not members.
    /// Fixes stale “Flicker Upload” (and other album) claims left behind by merge-only upserts.
    @discardableResult
    public func reconcileAlbumMembership(albumId: String, memberIDs: Set<String>) throws -> Int {
        var removed = 0
        for (id, photo) in photosByID {
            guard photo.belongsToAlbum(id: albumId) else { continue }
            guard !memberIDs.contains(id) else { continue }
            var updated = photo
            updated.removeAlbumMembership(id: albumId)
            photosByID[id] = updated
            removed += 1
        }
        if removed > 0 {
            try persistPhotos()
            FlickrLog.info(
                "Reconciled album \(albumId): dropped membership from \(removed) photo(s); kept \(memberIDs.count)"
            )
        }
        return removed
    }

    /// Stores Flickr’s photoset order for an album (complete walk only).
    public func setAlbumPhotoOrder(albumId: String, photoIDs: [String]) throws {
        albumPhotoOrders[albumId] = photoIDs
        try persistAlbumOrders()
    }

    public func albumPhotoOrder(albumId: String) -> [String]? {
        albumPhotoOrders[albumId]
    }

    /// Drops a photo from a cached photoset order after a local remove.
    public func removePhotoFromAlbumOrder(albumId: String, photoID: String) throws {
        guard var order = albumPhotoOrders[albumId] else { return }
        let before = order.count
        order.removeAll { $0 == photoID }
        guard order.count != before else { return }
        albumPhotoOrders[albumId] = order
        try persistAlbumOrders()
    }

    private func persistAlbumOrders() throws {
        let data = try JSONEncoder().encode(albumPhotoOrders)
        try data.write(to: albumOrdersURL, options: .atomic)
    }

    public func updateLocalFile(photoID: String, fileName: String?) throws {
        guard var photo = photosByID[photoID] else { return }
        photo.localFileName = fileName
        photo.lastSeen = Date()
        photosByID[photoID] = photo
        try persistPhotos()
    }

    public func clearLocalFile(photoID: String) throws {
        try updateLocalFile(photoID: photoID, fileName: nil)
    }

    public func clearAllLocalFiles() throws {
        var updated: [String: FlickrPhoto] = [:]
        for (id, photo) in photosByID {
            var copy = photo
            copy.localFileName = nil
            updated[id] = copy
        }
        photosByID = updated
        try persistPhotos()
    }

    public func isHidden(photoID: String) -> Bool {
        hiddenIDs.contains(photoID)
    }

    public func hide(photoID: String) throws {
        hiddenIDs.insert(photoID)
        try persistHidden()
    }

    public func unhide(photoID: String) throws {
        hiddenIDs.remove(photoID)
        try persistHidden()
    }

    /// Forgotten together with clearing the image cache.
    public func clearHidden() throws {
        hiddenIDs.removeAll()
        try persistHidden()
    }

    public func hiddenCount() -> Int {
        hiddenIDs.count
    }

    public func setAlbums(_ albums: [FlickrAlbum]) throws {
        let previousUsed = Dictionary(uniqueKeysWithValues: self.albums.compactMap { album in
            album.lastUsedAt.map { (album.id, $0) }
        })
        var merged = albums
        for index in merged.indices {
            if let used = previousUsed[merged[index].id] {
                merged[index].lastUsedAt = used
            }
        }
        self.albums = merged.sorted(by: FlickrAlbum.recencyDescending)
        try persistAlbums()
    }

    public func touchAlbum(
        id: String,
        at date: Date = Date(),
        insertingIfNeeded album: FlickrAlbum? = nil
    ) throws {
        if let index = albums.firstIndex(where: { $0.id == id }) {
            albums[index].lastUsedAt = date
        } else if var album, album.id == id {
            album.lastUsedAt = date
            albums.append(album)
        } else {
            return
        }
        albums.sort(by: FlickrAlbum.recencyDescending)
        try persistAlbums()
    }

    /// Persists an explicit order (caller already sorted / promoted).
    public func replaceAlbumsKeepingOrder(_ albums: [FlickrAlbum]) throws {
        self.albums = albums
        try persistAlbums()
    }

    public func getAlbums() -> [FlickrAlbum] {
        albums
    }

    private func persistAlbums() throws {
        let data = try JSONEncoder().encode(albums)
        try data.write(to: albumsURL, options: .atomic)
    }

    public func cursor() -> SyncCursor {
        syncCursor
    }

    public func setCursor(_ cursor: SyncCursor) throws {
        syncCursor = cursor
        let data = try JSONEncoder().encode(cursor)
        try data.write(to: cursorURL, options: .atomic)
    }

    public func photosWithLocalFilesOutside(
        privacy level: PrivacyLevel,
        exact: Bool = false
    ) -> [FlickrPhoto] {
        photosByID.values.filter { photo in
            photo.localFileName != nil && !photo.passes(level, exact: exact)
        }
    }

    private func persistPhotos() throws {
        let data = try JSONEncoder().encode(Array(photosByID.values))
        try data.write(to: fileURL, options: .atomic)
    }

    private func persistHidden() throws {
        let data = try JSONEncoder().encode(Array(hiddenIDs).sorted())
        try data.write(to: hiddenURL, options: .atomic)
    }
}
