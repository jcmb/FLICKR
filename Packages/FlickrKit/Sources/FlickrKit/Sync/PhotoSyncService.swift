import Foundation

/// Performs at most one Flickr list/metadata call per invocation (rate limiter enforces 1/min).
public actor PhotoSyncService {
    private let api: FlickrAPIClient
    private let metadata: PhotoMetadataStore

    public init(api: FlickrAPIClient, metadata: PhotoMetadataStore) {
        self.api = api
        self.metadata = metadata
    }

    public enum SyncResult: Sendable {
        case fetchedPhotos(count: Int, page: Int, pages: Int)
        case fetchedAlbums(count: Int)
        case complete
    }

    /// Advances sync by a single API call based on current settings/source.
    /// Pass `bypassRateLimit: true` for a one-shot cold-start fetch so the first frame isn't stuck behind the 1/min limiter.
    public func syncOneStep(settings: AppSettings, bypassRateLimit: Bool = false) async throws -> SyncResult {
        if settings.testMode {
            throw FlickrError.testModeBlocksNetwork
        }

        switch settings.source {
        case .photostream:
            let result = try await syncPhotostreamPage(bypassRateLimit: bypassRateLimit)
            FlickrLog.info("Sync photostream → \(String(describing: result))")
            return result
        case .album(let id, _):
            var cursor = await metadata.cursor()
            if !cursor.albumsListFetched {
                let result = try await syncAlbumList(bypassRateLimit: bypassRateLimit)
                FlickrLog.info("Sync album list → \(String(describing: result))")
                return result
            }
            if cursor.activeAlbumId != id {
                cursor.activeAlbumId = id
                cursor.albumPhotoPage = 1
                cursor.albumSyncMemberIDs = []
                try await metadata.setCursor(cursor)
            } else if cursor.albumPhotoPage > 1, cursor.albumSyncMemberIDs.isEmpty {
                // Mid-pass without accumulated members (upgrade / interrupted) — restart the walk
                // so reconcile can't drop still-valid members from unseen pages.
                cursor.albumPhotoPage = 1
                try await metadata.setCursor(cursor)
            }
            let result = try await syncAlbumPhotosPage(albumId: id, bypassRateLimit: bypassRateLimit)
            FlickrLog.info("Sync album \(id) → \(String(describing: result))")
            return result
        }
    }

    /// Manual album refresh — bypasses the 1 call/minute metadata rate limit.
    public func refreshAlbumList(settings: AppSettings) async throws -> SyncResult {
        if settings.testMode {
            throw FlickrError.testModeBlocksNetwork
        }
        return try await syncAlbumList(bypassRateLimit: true)
    }

    private func syncPhotostreamPage(bypassRateLimit: Bool = false) async throws -> SyncResult {
        var cursor = await metadata.cursor()
        let page = try await api.fetchPhotostream(
            page: cursor.photostreamPage,
            perPage: 50,
            bypassRateLimit: bypassRateLimit
        )
        try await metadata.upsert(page.photos)
        if page.page >= page.pages {
            cursor.photostreamPage = 1
        } else {
            cursor.photostreamPage = page.page + 1
        }
        try await metadata.setCursor(cursor)
        if page.photos.isEmpty && page.pages <= 1 {
            return .complete
        }
        return .fetchedPhotos(count: page.photos.count, page: page.page, pages: page.pages)
    }

    private func syncAlbumList(bypassRateLimit: Bool) async throws -> SyncResult {
        let albums = try await api.fetchAlbums(bypassRateLimit: bypassRateLimit)
        try await metadata.setAlbums(albums)
        var cursor = await metadata.cursor()
        cursor.albumsListFetched = true
        try await metadata.setCursor(cursor)
        return .fetchedAlbums(count: albums.count)
    }

    private func syncAlbumPhotosPage(albumId: String, bypassRateLimit: Bool = false) async throws -> SyncResult {
        var cursor = await metadata.cursor()
        if cursor.albumPhotoPage <= 1 {
            cursor.albumSyncMemberIDs = []
            cursor.albumPhotoPage = 1
        }
        let albumTitle = await metadata.getAlbums().first(where: { $0.id == albumId })?.title
        let page = try await api.fetchAlbumPhotos(
            photosetId: albumId,
            albumTitle: albumTitle,
            page: cursor.albumPhotoPage,
            perPage: 50,
            bypassRateLimit: bypassRateLimit
        )
        try await metadata.upsert(page.photos)
        // Preserve Flickr photoset order across pages (do not uniquify via Set).
        var orderedIDs = cursor.albumSyncMemberIDs
        var seen = Set(orderedIDs)
        for id in page.photos.map(\.id) where !seen.contains(id) {
            orderedIDs.append(id)
            seen.insert(id)
        }
        cursor.albumSyncMemberIDs = orderedIDs
        let pages = max(page.pages, 1)
        if page.page >= pages {
            try await metadata.setAlbumPhotoOrder(albumId: albumId, photoIDs: orderedIDs)
            let pruned = try await metadata.reconcileAlbumMembership(
                albumId: albumId,
                memberIDs: seen
            )
            FlickrLog.info(
                "Album \(albumTitle ?? albumId) sync complete — \(orderedIDs.count) in Flickr order"
                    + (pruned > 0 ? "; pruned \(pruned) stale membership(s)" : "")
            )
            cursor.albumPhotoPage = 1
            cursor.albumSyncMemberIDs = []
        } else {
            cursor.albumPhotoPage = page.page + 1
        }
        try await metadata.setCursor(cursor)
        return .fetchedPhotos(count: page.photos.count, page: page.page, pages: pages)
    }

    /// Album memberships only — never pulls EXIF/getInfo (safe for playlist / basic-info paths).
    /// Default respects the shared 1 call/minute limiter.
    /// Pass `force: true` to always re-fetch getAllContexts (album editor / stale cache heal).
    @discardableResult
    public func enrichAlbumContexts(
        photoID: String,
        bypassRateLimit: Bool = false,
        force: Bool = false
    ) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        // Stale “Flicker Upload” claims are common after list-sync merges — re-verify against Flickr.
        let hasUploadInboxClaim = photo.albumMemberships.contains(where: \.isUploadInbox)
            || (photo.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
        let titlesComplete = !photo.albumMemberships.contains(where: { $0.title.isEmpty })
        if !force,
           photo.albumContextsFetched,
           titlesComplete,
           !hasUploadInboxClaim {
            return photo
        }
        let memberships = try await api.fetchPhotoContexts(
            photoID: photoID,
            bypassRateLimit: bypassRateLimit
        )
        photo.replaceAlbumMemberships(memberships)
        try await metadata.replacePhoto(photo)
        FlickrLog.info(
            memberships.isEmpty
                ? "Album contexts for \(photoID): (none)"
                : "Album contexts for \(photoID): \(memberships.map(\.title).joined(separator: ", "))"
        )
        return photo
    }

    /// Fetches getInfo (geo/tags) + optional EXIF + album contexts (user-initiated overlay).
    @discardableResult
    public func enrichPhotoDetails(
        photoID: String,
        includeExif: Bool = true
    ) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        let needsTagIDs = !photo.tags.isEmpty && photo.tagDetails.isEmpty
        let needsInfo = !photo.detailsFetched || !photo.hasGeoCoordinates || needsTagIDs
        let needsExif = includeExif && (!photo.detailsFetched || photo.camera == nil)
        let needsAlbums = !photo.albumContextsFetched
            || photo.albumMemberships.contains(where: { $0.title.isEmpty })

        if needsInfo {
            do {
                let info = try await api.fetchPhotoInfo(photoID: photoID, bypassRateLimit: true)
                photo.mergeDetails(from: info)
                // getInfo is authoritative for tag ids (needed to remove tags).
                photo.applyTagDetails(info.tagDetails)
                FlickrLog.info(
                    "Enriched getInfo for \(photoID) lat=\(photo.latitude.map(String.init(describing:)) ?? "nil") lon=\(photo.longitude.map(String.init(describing:)) ?? "nil")"
                )
            } catch {
                FlickrLog.error("getInfo failed for \(photoID): \(error.localizedDescription)")
            }
        }

        if needsExif {
            do {
                let exif = try await api.fetchPhotoExif(photoID: photoID, bypassRateLimit: true)
                photo.camera = exif.camera ?? photo.camera
                photo.lens = exif.lens ?? photo.lens
                photo.focalLength = exif.focalLength ?? photo.focalLength
                photo.aperture = exif.aperture ?? photo.aperture
                photo.exposure = exif.exposure ?? photo.exposure
                photo.iso = exif.iso ?? photo.iso
            } catch {
                FlickrLog.error("getExif failed for \(photoID): \(error.localizedDescription)")
            }
        }

        if needsAlbums {
            do {
                let memberships = try await api.fetchPhotoContexts(photoID: photoID, bypassRateLimit: true)
                // Absolute replace so “not in any album” is accurate after a successful fetch.
                photo.replaceAlbumMemberships(memberships)
                FlickrLog.info(
                    memberships.isEmpty
                        ? "Enriched albums for \(photoID): (none)"
                        : "Enriched albums for \(photoID): \(memberships.map(\.title).joined(separator: ", "))"
                )
            } catch {
                FlickrLog.error("getAllContexts failed for \(photoID): \(error.localizedDescription)")
            }
        }

        photo.detailsFetched = true
        try await metadata.replacePhoto(photo)
        FlickrLog.info("Enriched details for photo \(photoID) camera=\(photo.camera ?? "nil")")
        return photo
    }

    /// Changes photo visibility on Flickr (`write` OAuth required). Keeps comment/meta perms.
    @discardableResult
    public func setPhotoPrivacy(photoID: String, level: PrivacyLevel) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        let existing = try await api.fetchPhotoPerms(photoID: photoID, bypassRateLimit: true)
        let flags = level.visibilityFlags
        try await api.setPhotoPerms(
            photoID: photoID,
            isPublic: flags.isPublic,
            isFriend: flags.isFriend,
            isFamily: flags.isFamily,
            permComment: existing.permComment,
            permAddMeta: existing.permAddMeta,
            bypassRateLimit: true
        )
        photo.isPublic = flags.isPublic
        photo.isFriend = flags.isFriend
        photo.isFamily = flags.isFamily
        try await metadata.replacePhoto(photo)
        FlickrLog.info("Set privacy for \(photoID) → \(level.title)")
        return photo
    }

    /// Finds an album by title (local, then Flickr list). Creates it with `primaryPhotoID` if missing.
    public func ensureAlbum(
        titled title: String,
        primaryPhotoID: String
    ) async throws -> (album: FlickrAlbum, created: Bool) {
        if let local = await metadata.getAlbums().first(where: { FlickrAlbum.titlesMatch($0.title, title) }) {
            return (local, false)
        }
        let remote = try await api.fetchAlbums(bypassRateLimit: true)
        try await metadata.setAlbums(remote)
        if let existing = remote.first(where: { FlickrAlbum.titlesMatch($0.title, title) }) {
            return (existing, false)
        }
        let created = try await api.createAlbum(
            title: title,
            primaryPhotoID: primaryPhotoID,
            description: title == FlickrAlbum.toDeleteTitle
                ? "Photos marked for deletion from FLICKR."
                : nil
        )
        try await metadata.touchAlbum(id: created.id, insertingIfNeeded: created)
        FlickrLog.info("Created album “\(title)” id=\(created.id) primary=\(primaryPhotoID)")
        return (created, true)
    }

    /// Soft-delete: file into ``FlickrAlbum/toDeleteTitle`` (create if needed) and set completely private.
    @discardableResult
    public func markPhotoForDeletion(photoID: String) async throws -> FlickrPhoto {
        let ensured = try await ensureAlbum(
            titled: FlickrAlbum.toDeleteTitle,
            primaryPhotoID: photoID
        )
        var photo: FlickrPhoto
        if ensured.created {
            // Creating the set already added this photo as primary — refresh memberships.
            guard var local = await metadata.photo(id: photoID) else {
                throw FlickrError.decoding("Unknown photo \(photoID)")
            }
            let memberships = try await api.fetchPhotoContexts(photoID: photoID, bypassRateLimit: true)
            var filled = await membershipsWithTitlesFilled(memberships)
            if !filled.contains(where: { $0.id == ensured.album.id }) {
                filled.append(PhotoAlbumMembership(id: ensured.album.id, title: ensured.album.title))
            }
            // Clear Flicker Upload if still present.
            let uploadIDs = await uploadInboxIDs(memberships: filled)
            for uploadID in uploadIDs where uploadID != ensured.album.id {
                do {
                    try await api.removePhotoFromAlbum(
                        photosetID: uploadID,
                        photoID: photoID,
                        bypassRateLimit: true
                    )
                } catch FlickrError.api(let code, _) where code == 2 || code == 3 {
                    // Already gone.
                }
                filled.removeAll { $0.id == uploadID }
            }
            local.replaceAlbumMemberships(filled)
            try await metadata.replacePhoto(local)
            photo = local
        } else {
            photo = try await addPhotoToAlbum(photoID: photoID, album: ensured.album)
        }
        photo = try await setPhotoPrivacy(photoID: photoID, level: .completelyPrivate)
        FlickrLog.info("Marked \(photoID) for deletion → \(FlickrAlbum.toDeleteTitle) · private")
        return photo
    }

    public struct AlbumAssignmentResult: Sendable {
        public let photo: FlickrPhoto
        public let removedAlbumTitles: [String]
    }

    @discardableResult
    public func addPhotoToAlbum(
        photoID: String,
        album: FlickrAlbum,
        alsoRemoveFromAlbumID: String? = nil
    ) async throws -> FlickrPhoto {
        try await addPhotoToAlbumDetailed(
            photoID: photoID,
            album: album,
            alsoRemoveFromAlbumID: alsoRemoveFromAlbumID
        ).photo
    }

    @discardableResult
    public func addPhotoToAlbumDetailed(
        photoID: String,
        album: FlickrAlbum,
        alsoRemoveFromAlbumID: String? = nil
    ) async throws -> AlbumAssignmentResult {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }

        let locallyKnown = photo.albumMemberships.contains(where: { $0.id == album.id })
        if !locallyKnown {
            do {
                try await api.addPhotoToAlbum(
                    photosetID: album.id,
                    photoID: photoID,
                    bypassRateLimit: true
                )
            } catch FlickrError.api(let code, _) where code == 3 {
                // Local membership cache was stale — Flickr already has this photo in the set.
                FlickrLog.info(
                    "addPhoto \(photoID) already in set \(album.id) — treating as success and refreshing contexts"
                )
            }
        }

        // Prefer server memberships so the Add list stays accurate after stale-cache adds.
        var memberships: [PhotoAlbumMembership]
        do {
            memberships = try await api.fetchPhotoContexts(photoID: photoID, bypassRateLimit: true)
        } catch {
            memberships = photo.albumMemberships
            FlickrLog.error("getAllContexts after add failed: \(error.localizedDescription)")
        }
        if !memberships.contains(where: { $0.id == album.id }) {
            memberships.append(PhotoAlbumMembership(id: album.id, title: album.title))
        }
        memberships = await membershipsWithTitlesFilled(memberships)

        var removedAlbumTitles: [String] = []

        // Filing into a real album clears the staging “Flicker Upload” membership.
        if !album.isUploadInbox {
            let uploadIDs = await uploadInboxIDs(memberships: memberships)
            for uploadID in uploadIDs where uploadID != album.id {
                let title = memberships.first(where: { $0.id == uploadID })?.title
                    ?? FlickrAlbum.uploadInboxTitle
                if await removeMembership(
                    photoID: photoID,
                    albumID: uploadID,
                    memberships: &memberships
                ) {
                    removedAlbumTitles.append(title.isEmpty ? FlickrAlbum.uploadInboxTitle : title)
                    FlickrLog.info(
                        "Removed \(photoID) from staging album \(title) (\(uploadID)) after add to \(album.title)"
                    )
                }
            }
        }

        // Optional move: leave the Library album when assigning elsewhere.
        if let sourceAlbumID = alsoRemoveFromAlbumID,
           sourceAlbumID != album.id,
           memberships.contains(where: { $0.id == sourceAlbumID }) {
            let membershipTitle = memberships.first(where: { $0.id == sourceAlbumID })?.title
            let catalogTitle = await metadata.getAlbums().first(where: { $0.id == sourceAlbumID })?.title
            let title = {
                if let membershipTitle, !membershipTitle.isEmpty { return membershipTitle }
                if let catalogTitle, !catalogTitle.isEmpty { return catalogTitle }
                return "album"
            }()
            if await removeMembership(
                photoID: photoID,
                albumID: sourceAlbumID,
                memberships: &memberships
            ) {
                removedAlbumTitles.append(title)
                FlickrLog.info(
                    "Removed \(photoID) from current album \(title) (\(sourceAlbumID)) after add to \(album.title)"
                )
            }
        }

        photo.replaceAlbumMemberships(memberships)
        try await metadata.replacePhoto(photo)
        try await metadata.touchAlbum(id: album.id, insertingIfNeeded: album)
        FlickrLog.info(
            removedAlbumTitles.isEmpty
                ? "Added \(photoID) to album \(album.title)"
                : "Added \(photoID) to album \(album.title); cleared \(removedAlbumTitles.joined(separator: ", "))"
        )
        return AlbumAssignmentResult(photo: photo, removedAlbumTitles: removedAlbumTitles)
    }

    private func removeMembership(
        photoID: String,
        albumID: String,
        memberships: inout [PhotoAlbumMembership]
    ) async -> Bool {
        do {
            try await api.removePhotoFromAlbum(
                photosetID: albumID,
                photoID: photoID,
                bypassRateLimit: true
            )
            memberships.removeAll { $0.id == albumID }
            try? await metadata.removePhotoFromAlbumOrder(albumId: albumID, photoID: photoID)
            return true
        } catch FlickrError.api(let code, _) where code == 2 || code == 3 {
            // Not in set / already handled — drop local membership anyway.
            memberships.removeAll { $0.id == albumID }
            try? await metadata.removePhotoFromAlbumOrder(albumId: albumID, photoID: photoID)
            FlickrLog.info("Album remove skipped code=\(code) for \(albumID)")
            return true
        } catch {
            FlickrLog.error(
                "Failed removing \(photoID) from \(albumID): \(error.localizedDescription)"
            )
            return false
        }
    }

    private func membershipsWithTitlesFilled(
        _ memberships: [PhotoAlbumMembership]
    ) async -> [PhotoAlbumMembership] {
        let albumsByID = Dictionary(
            uniqueKeysWithValues: await metadata.getAlbums().map { ($0.id, $0.title) }
        )
        return memberships.map { membership in
            if !membership.title.isEmpty { return membership }
            if let title = albumsByID[membership.id], !title.isEmpty {
                return PhotoAlbumMembership(id: membership.id, title: title)
            }
            return membership
        }
    }

    private func uploadInboxIDs(memberships: [PhotoAlbumMembership]) async -> Set<String> {
        let albums = await metadata.getAlbums()
        let knownUploadIDs = Set(albums.filter(\.isUploadInbox).map(\.id))
        let titlesByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0.title) })
        return Set(
            memberships.compactMap { membership in
                if membership.isUploadInbox || knownUploadIDs.contains(membership.id) {
                    return membership.id
                }
                // Contexts sometimes return empty titles — fall back to the local album list.
                if let title = titlesByID[membership.id], FlickrAlbum.titlesMatchUploadInbox(title) {
                    return membership.id
                }
                return nil
            }
        )
    }

    @discardableResult
    public func removePhotoFromAlbum(photoID: String, albumID: String) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        do {
            try await api.removePhotoFromAlbum(
                photosetID: albumID,
                photoID: photoID,
                bypassRateLimit: true
            )
        } catch FlickrError.api(let code, _) where code == 3 {
            // Local membership was stale — Flickr says the photo is already not in the set.
            FlickrLog.info(
                "removePhoto \(photoID) not in set \(albumID) — treating as success and refreshing contexts"
            )
        }

        var memberships: [PhotoAlbumMembership]
        do {
            memberships = try await api.fetchPhotoContexts(photoID: photoID, bypassRateLimit: true)
        } catch {
            memberships = photo.albumMemberships.filter { $0.id != albumID }
            FlickrLog.error("getAllContexts after remove failed: \(error.localizedDescription)")
        }
        memberships = await membershipsWithTitlesFilled(memberships)
        // Ensure the removed album is gone even if contexts are briefly stale.
        memberships.removeAll { $0.id == albumID }

        photo.replaceAlbumMemberships(memberships)
        try await metadata.replacePhoto(photo)
        try? await metadata.removePhotoFromAlbumOrder(albumId: albumID, photoID: photoID)
        FlickrLog.info("Removed \(photoID) from album \(albumID)")
        return photo
    }

    /// Formats tags for `flickr.photos.addTags` (quotes multi-word values).
    public static func formatTagsForAPI(_ tags: [String]) -> String {
        tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { tag in
                if tag.contains(where: { $0.isWhitespace }) {
                    return "\"\(tag)\""
                }
                return tag
            }
            .joined(separator: " ")
    }

    @discardableResult
    public func addTags(photoID: String, tags: [String]) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        let formatted = Self.formatTagsForAPI(tags)
        guard !formatted.isEmpty else { return photo }
        try await api.addTags(photoID: photoID, tags: formatted, bypassRateLimit: true)
        let info = try await api.fetchPhotoInfo(photoID: photoID, bypassRateLimit: true)
        photo.mergeDetails(from: info)
        photo.applyTagDetails(info.tagDetails)
        photo.detailsFetched = true
        try await metadata.replacePhoto(photo)
        FlickrLog.info("Added tags to \(photoID): \(formatted)")
        return photo
    }

    @discardableResult
    public func removeTag(photoID: String, tagID: String) async throws -> FlickrPhoto {
        guard var photo = await metadata.photo(id: photoID) else {
            throw FlickrError.decoding("Unknown photo \(photoID)")
        }
        try await api.removeTag(tagID: tagID, bypassRateLimit: true)
        let info = try await api.fetchPhotoInfo(photoID: photoID, bypassRateLimit: true)
        photo.mergeDetails(from: info)
        photo.applyTagDetails(info.tagDetails)
        photo.detailsFetched = true
        try await metadata.replacePhoto(photo)
        FlickrLog.info("Removed tag \(tagID) from \(photoID)")
        return photo
    }
}
