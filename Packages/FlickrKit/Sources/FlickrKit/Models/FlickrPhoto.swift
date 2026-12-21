import Foundation

public struct FlickrPhoto: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var isPublic: Bool
    public var isFriend: Bool
    public var isFamily: Bool
    public var dateTaken: Date?
    public var dateUpload: Date?
    public var urlH: String?
    public var urlK: String?
    public var urlB: String?
    public var urlC: String?
    public var albumId: String?
    public var albumIndex: Int?
    /// Per-album photoset positions from `photosets.getPhotos` (Flickr album order).
    /// A single `albumIndex` is not enough — photos often belong to multiple albums.
    public var albumPositions: [String: Int]
    /// Title for `albumId` when known (from album sync or contexts).
    public var albumTitle: String?
    /// All albums this photo belongs to (from flickr.photos.getAllContexts).
    public var albumMemberships: [PhotoAlbumMembership]
    /// True after we've asked Flickr for album contexts (even if the photo is in none).
    public var albumContextsFetched: Bool
    public var inPhotostream: Bool
    public var localFileName: String?
    public var lastSeen: Date?

    // List extras / getInfo
    public var photoDescription: String?
    public var tags: [String]
    public var machineTags: [String]
    /// Tags with Flickr ids (from getInfo). Required to remove tags via the API.
    public var tagDetails: [PhotoTag]
    public var latitude: Double?
    public var longitude: Double?
    public var geoAccuracy: Int?
    /// Cached reverse-geocoded place label for the current coordinates.
    public var placeName: String?
    /// Coordinate key used when `placeName` was resolved (`lat,lon` at 5 decimals).
    public var placeNameCoordinateKey: String?
    public var views: Int?
    public var license: Int?
    public var media: String?
    public var lastUpdate: Date?

    // EXIF (from flickr.photos.getExif)
    public var camera: String?
    public var lens: String?
    public var focalLength: String?
    public var aperture: String?
    public var exposure: String?
    public var iso: String?
    public var detailsFetched: Bool
    /// How often this photo should appear in random playback. Survives image cache eviction.
    public var playbackFrequency: PlaybackFrequency?

    public init(
        id: String,
        title: String = "",
        isPublic: Bool = false,
        isFriend: Bool = false,
        isFamily: Bool = false,
        dateTaken: Date? = nil,
        dateUpload: Date? = nil,
        urlH: String? = nil,
        urlK: String? = nil,
        urlB: String? = nil,
        urlC: String? = nil,
        albumId: String? = nil,
        albumIndex: Int? = nil,
        albumPositions: [String: Int] = [:],
        albumTitle: String? = nil,
        albumMemberships: [PhotoAlbumMembership] = [],
        albumContextsFetched: Bool = false,
        inPhotostream: Bool = false,
        localFileName: String? = nil,
        lastSeen: Date? = nil,
        photoDescription: String? = nil,
        tags: [String] = [],
        machineTags: [String] = [],
        tagDetails: [PhotoTag] = [],
        latitude: Double? = nil,
        longitude: Double? = nil,
        geoAccuracy: Int? = nil,
        placeName: String? = nil,
        placeNameCoordinateKey: String? = nil,
        views: Int? = nil,
        license: Int? = nil,
        media: String? = nil,
        lastUpdate: Date? = nil,
        camera: String? = nil,
        lens: String? = nil,
        focalLength: String? = nil,
        aperture: String? = nil,
        exposure: String? = nil,
        iso: String? = nil,
        detailsFetched: Bool = false,
        playbackFrequency: PlaybackFrequency? = nil
    ) {
        self.id = id
        self.title = title
        self.isPublic = isPublic
        self.isFriend = isFriend
        self.isFamily = isFamily
        self.dateTaken = dateTaken
        self.dateUpload = dateUpload
        self.urlH = urlH
        self.urlK = urlK
        self.urlB = urlB
        self.urlC = urlC
        self.albumId = albumId
        self.albumIndex = albumIndex
        self.albumPositions = albumPositions
        if let albumId, let albumIndex, self.albumPositions[albumId] == nil {
            self.albumPositions[albumId] = albumIndex
        }
        self.albumTitle = albumTitle
        self.albumMemberships = albumMemberships
        self.albumContextsFetched = albumContextsFetched
        self.inPhotostream = inPhotostream
        self.localFileName = localFileName
        self.lastSeen = lastSeen
        self.photoDescription = photoDescription
        self.tags = tags
        self.machineTags = machineTags
        self.tagDetails = tagDetails
        self.latitude = latitude
        self.longitude = longitude
        self.geoAccuracy = geoAccuracy
        self.placeName = placeName
        self.placeNameCoordinateKey = placeNameCoordinateKey
        self.views = views
        self.license = license
        self.media = media
        self.lastUpdate = lastUpdate
        self.camera = camera
        self.lens = lens
        self.focalLength = focalLength
        self.aperture = aperture
        self.exposure = exposure
        self.iso = iso
        self.detailsFetched = detailsFetched
        self.playbackFrequency = playbackFrequency
    }

    public var sortDate: Date {
        dateTaken ?? dateUpload ?? .distantPast
    }

    public var hasCoordinates: Bool {
        latitude != nil && longitude != nil
    }

    public func passes(_ level: PrivacyLevel) -> Bool {
        level.allows(isPublic: isPublic, isFriend: isFriend, isFamily: isFamily)
    }

    public func matchesExactly(_ level: PrivacyLevel) -> Bool {
        level.matchesExactly(isPublic: isPublic, isFriend: isFriend, isFamily: isFamily)
    }

    public func passes(_ level: PrivacyLevel, exact: Bool) -> Bool {
        exact ? matchesExactly(level) : passes(level)
    }

    /// Flickr privacy level that matches this photo’s visibility flags exactly.
    public var exactPrivacyLevel: PrivacyLevel {
        if isPublic { return .publicOnly }
        if isFriend && isFamily { return .friendsAndFamily }
        if isFriend { return .friends }
        if isFamily { return .family }
        return .completelyPrivate
    }

    /// True when album memberships or a synced album id indicate album membership.
    public var isInAnyAlbum: Bool {
        if !albumMemberships.isEmpty { return true }
        if let albumId, !albumId.isEmpty { return true }
        return false
    }

    /// Replaces tag details and keeps the string tag lists in sync.
    public mutating func applyTagDetails(_ details: [PhotoTag]) {
        tagDetails = details
        tags = details.filter { !$0.isMachineTag }.map(\.raw)
        machineTags = details.filter(\.isMachineTag).map(\.raw)
    }

    /// Replaces album memberships (used after add/remove album API calls).
    public mutating func replaceAlbumMemberships(_ memberships: [PhotoAlbumMembership]) {
        albumMemberships = memberships.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        albumContextsFetched = true
        let keptIDs = Set(albumMemberships.map(\.id))
        albumPositions = albumPositions.filter { keptIDs.contains($0.key) }
        if let first = albumMemberships.first {
            albumId = first.id
            albumTitle = first.title
            albumIndex = albumPositions[first.id]
        } else {
            albumId = nil
            albumTitle = nil
            albumIndex = nil
        }
    }

    /// Drops one album claim without treating getAllContexts as complete.
    /// Used when a photoset sync proves the photo is no longer in that set.
    public mutating func removeAlbumMembership(id: String) {
        let had = albumId == id || albumMemberships.contains(where: { $0.id == id })
        guard had else { return }
        albumMemberships.removeAll { $0.id == id }
        albumPositions.removeValue(forKey: id)
        if albumId == id {
            if let first = albumMemberships.first {
                albumId = first.id
                albumTitle = first.title
                albumIndex = albumPositions[first.id]
            } else {
                albumId = nil
                albumTitle = nil
                albumIndex = nil
            }
        }
    }

    public func belongsToAlbum(id: String) -> Bool {
        albumId == id || albumMemberships.contains(where: { $0.id == id })
    }

    /// Photoset order index for a specific album (Flickr album order).
    public func albumPosition(for albumID: String) -> Int {
        if let idx = albumPositions[albumID] { return idx }
        if albumId == albumID { return albumIndex ?? Int.max }
        return Int.max
    }

    public mutating func setAlbumPosition(_ index: Int, for albumID: String, title: String? = nil) {
        albumPositions[albumID] = index
        if albumId == nil || albumId == albumID {
            albumId = albumID
            albumIndex = index
            if let title, !title.isEmpty {
                albumTitle = title
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, isPublic, isFriend, isFamily, dateTaken, dateUpload
        case urlH, urlK, urlB, urlC, albumId, albumIndex, albumPositions, albumTitle, albumMemberships, albumContextsFetched, inPhotostream
        case localFileName, lastSeen
        case photoDescription, tags, machineTags, tagDetails
        case latitude, longitude, geoAccuracy, placeName, placeNameCoordinateKey
        case views, license, media, lastUpdate
        case camera, lens, focalLength, aperture, exposure, iso, detailsFetched
        case playbackFrequency
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case preferredInfoDetailLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
        isFriend = try c.decodeIfPresent(Bool.self, forKey: .isFriend) ?? false
        isFamily = try c.decodeIfPresent(Bool.self, forKey: .isFamily) ?? false
        dateTaken = try c.decodeIfPresent(Date.self, forKey: .dateTaken)
        dateUpload = try c.decodeIfPresent(Date.self, forKey: .dateUpload)
        urlH = try c.decodeIfPresent(String.self, forKey: .urlH)
        urlK = try c.decodeIfPresent(String.self, forKey: .urlK)
        urlB = try c.decodeIfPresent(String.self, forKey: .urlB)
        urlC = try c.decodeIfPresent(String.self, forKey: .urlC)
        albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        albumIndex = try c.decodeIfPresent(Int.self, forKey: .albumIndex)
        albumPositions = try c.decodeIfPresent([String: Int].self, forKey: .albumPositions) ?? [:]
        if let albumId, let albumIndex, albumPositions[albumId] == nil {
            albumPositions[albumId] = albumIndex
        }
        albumTitle = try c.decodeIfPresent(String.self, forKey: .albumTitle)
        albumMemberships = try c.decodeIfPresent([PhotoAlbumMembership].self, forKey: .albumMemberships) ?? []
        albumContextsFetched = try c.decodeIfPresent(Bool.self, forKey: .albumContextsFetched)
            ?? !albumMemberships.isEmpty
        inPhotostream = try c.decodeIfPresent(Bool.self, forKey: .inPhotostream) ?? false
        localFileName = try c.decodeIfPresent(String.self, forKey: .localFileName)
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen)
        photoDescription = try c.decodeIfPresent(String.self, forKey: .photoDescription)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        machineTags = try c.decodeIfPresent([String].self, forKey: .machineTags) ?? []
        tagDetails = try c.decodeIfPresent([PhotoTag].self, forKey: .tagDetails) ?? []
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        geoAccuracy = try c.decodeIfPresent(Int.self, forKey: .geoAccuracy)
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        placeNameCoordinateKey = try c.decodeIfPresent(String.self, forKey: .placeNameCoordinateKey)
        views = try c.decodeIfPresent(Int.self, forKey: .views)
        license = try c.decodeIfPresent(Int.self, forKey: .license)
        media = try c.decodeIfPresent(String.self, forKey: .media)
        lastUpdate = try c.decodeIfPresent(Date.self, forKey: .lastUpdate)
        camera = try c.decodeIfPresent(String.self, forKey: .camera)
        lens = try c.decodeIfPresent(String.self, forKey: .lens)
        focalLength = try c.decodeIfPresent(String.self, forKey: .focalLength)
        aperture = try c.decodeIfPresent(String.self, forKey: .aperture)
        exposure = try c.decodeIfPresent(String.self, forKey: .exposure)
        iso = try c.decodeIfPresent(String.self, forKey: .iso)
        detailsFetched = try c.decodeIfPresent(Bool.self, forKey: .detailsFetched) ?? false
        playbackFrequency = try c.decodeIfPresent(PlaybackFrequency.self, forKey: .playbackFrequency)
        // Drop legacy info-detail preference; playback frequency replaces that control.
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        _ = try legacy.decodeIfPresent(PhotoInfoDetailLevel.self, forKey: .preferredInfoDetailLevel)
    }

    /// Prefer non-empty / richer values from `other` when merging list + detail responses.
    public mutating func mergeDetails(from other: FlickrPhoto) {
        if !other.title.isEmpty { title = other.title }
        if let v = other.photoDescription, !v.isEmpty { photoDescription = v }
        if !other.tagDetails.isEmpty {
            applyTagDetails(other.tagDetails)
        } else {
            if !other.tags.isEmpty { tags = other.tags }
            if !other.machineTags.isEmpty { machineTags = other.machineTags }
        }
        if other.hasGeoCoordinates {
            let keyChanged: Bool = {
                guard let lat = other.latitude, let lon = other.longitude,
                      let existingLat = latitude, let existingLon = longitude else {
                    return true
                }
                return LocationFormat.coordinateKey(latitude: lat, longitude: lon)
                    != LocationFormat.coordinateKey(latitude: existingLat, longitude: existingLon)
            }()
            latitude = other.latitude
            longitude = other.longitude
            if let v = other.geoAccuracy { geoAccuracy = v }
            if keyChanged {
                placeName = other.placeName
                placeNameCoordinateKey = other.placeNameCoordinateKey
            } else if placeName == nil {
                placeName = other.placeName
                placeNameCoordinateKey = other.placeNameCoordinateKey
            }
        } else if let v = other.geoAccuracy {
            geoAccuracy = v
        }
        if let v = other.placeName, !v.isEmpty, placeName == nil {
            placeName = v
            placeNameCoordinateKey = other.placeNameCoordinateKey ?? placeNameCoordinateKey
        }
        if let v = other.views { views = v }
        if let v = other.license { license = v }
        if let v = other.media, !v.isEmpty { media = v }
        if let v = other.lastUpdate { lastUpdate = v }
        if let v = other.dateTaken { dateTaken = v }
        if let v = other.dateUpload { dateUpload = v }
        if let v = other.camera, !v.isEmpty { camera = v }
        if let v = other.lens, !v.isEmpty { lens = v }
        if let v = other.focalLength, !v.isEmpty { focalLength = v }
        if let v = other.aperture, !v.isEmpty { aperture = v }
        if let v = other.exposure, !v.isEmpty { exposure = v }
        if let v = other.iso, !v.isEmpty { iso = v }
        if other.detailsFetched { detailsFetched = true }
        if let v = other.urlH { urlH = v }
        if let v = other.urlK { urlK = v }
        if let v = other.urlB { urlB = v }
        if let v = other.urlC { urlC = v }
        if let v = other.albumId { albumId = v }
        if let v = other.albumIndex { albumIndex = v }
        for (albumID, index) in other.albumPositions {
            albumPositions[albumID] = index
        }
        if let otherAlbumId = other.albumId, let otherIndex = other.albumIndex {
            albumPositions[otherAlbumId] = otherIndex
        }
        if let v = other.albumTitle, !v.isEmpty { albumTitle = v }
        if !other.albumMemberships.isEmpty {
            mergeAlbumMemberships(other.albumMemberships)
        }
        if other.albumContextsFetched {
            albumContextsFetched = true
        }
        // Never overwrite a saved frequency preference from a list/API payload that lacks one.
        if playbackFrequency == nil {
            playbackFrequency = other.playbackFrequency
        }
    }

    public mutating func mergeAlbumMemberships(_ memberships: [PhotoAlbumMembership]) {
        var byID = Dictionary(uniqueKeysWithValues: albumMemberships.map { ($0.id, $0) })
        for membership in memberships {
            if let existing = byID[membership.id] {
                if !membership.title.isEmpty {
                    byID[membership.id] = PhotoAlbumMembership(id: membership.id, title: membership.title)
                } else {
                    byID[membership.id] = existing
                }
            } else {
                byID[membership.id] = membership
            }
        }
        albumMemberships = byID.values.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        if albumTitle == nil || albumTitle?.isEmpty == true {
            albumTitle = albumMemberships.first?.title
        }
        if albumId == nil {
            albumId = albumMemberships.first?.id
        }
        // List/photoset sync only learns partial memberships — never mark contexts complete here.
        // Only `replaceAlbumMemberships` (from getAllContexts) sets albumContextsFetched.
    }

    /// Human-readable album names for overlays.
    public var albumDisplayNames: [String] {
        let fromMemberships = albumMemberships
            .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !fromMemberships.isEmpty { return fromMemberships }
        if let albumTitle {
            let trimmed = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return [trimmed] }
        }
        return []
    }

    public var resolvedPlaybackFrequency: PlaybackFrequency {
        playbackFrequency ?? .default
    }
}

public enum FlickrLicense {
    public static func label(for id: Int?) -> String? {
        guard let id else { return nil }
        switch id {
        case 0: return "All Rights Reserved"
        case 1: return "CC BY-NC-SA"
        case 2: return "CC BY-NC"
        case 3: return "CC BY-NC-ND"
        case 4: return "CC BY"
        case 5: return "CC BY-SA"
        case 6: return "CC BY-ND"
        case 7: return "No known copyright"
        case 8: return "US Government Work"
        case 9: return "CC0"
        case 10: return "Public Domain Mark"
        default: return "License \(id)"
        }
    }
}
