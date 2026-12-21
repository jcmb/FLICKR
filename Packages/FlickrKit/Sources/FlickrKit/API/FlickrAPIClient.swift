import Foundation

public struct PhotoPage: Sendable {
    public let photos: [FlickrPhoto]
    public let page: Int
    public let pages: Int
    public let perPage: Int
    public let total: Int
}

public actor FlickrAPIClient {
    /// No trailing slash — required for correct OAuth signature base string.
    public static let restURL = URL(string: "https://api.flickr.com/services/rest")!

    private let credentials: FlickrCredentials
    private let rateLimiter: RateLimiter
    private let session: URLSession
    private var accessToken: OAuthToken?

    private let photoExtras = [
        "url_h", "url_k", "url_b", "url_c",
        "date_taken", "date_upload", "last_update",
        "original_format", "o_dims",
        "description", "tags", "machine_tags",
        "geo", "views", "license", "media"
    ].joined(separator: ",")

    public init(
        credentials: FlickrCredentials,
        accessToken: OAuthToken? = nil,
        rateLimiter: RateLimiter = .shared,
        session: URLSession = .shared
    ) {
        self.credentials = credentials
        self.accessToken = accessToken
        self.rateLimiter = rateLimiter
        self.session = session
    }

    public func setAccessToken(_ token: OAuthToken?) {
        accessToken = token
        if let token {
            FlickrLog.info("API access token set (nsid=\(token.userNSID ?? "nil"), user=\(token.username ?? "nil"))")
        } else {
            FlickrLog.info("API access token cleared")
        }
    }

    private func resolvedUserID() throws -> String {
        guard let token = accessToken, token.isValid else {
            throw FlickrError.notAuthenticated
        }
        if let nsid = token.userNSID?.trimmingCharacters(in: .whitespacesAndNewlines), !nsid.isEmpty {
            return nsid
        }
        // Authenticated alias; prefer NSID when present (avoids Flickr error 1 when auth is weak).
        return "me"
    }

    public func fetchPhotostream(
        page: Int = 1,
        perPage: Int = 50,
        bypassRateLimit: Bool = false
    ) async throws -> PhotoPage {
        let userID = try resolvedUserID()
        FlickrLog.info("fetchPhotostream page=\(page) user_id=\(userID) bypassRateLimit=\(bypassRateLimit)")
        return try await call(
            method: "flickr.people.getPhotos",
            params: [
                "user_id": userID,
                "page": String(page),
                "per_page": String(perPage),
                "extras": photoExtras
            ],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parsePhotoPage(json, albumId: nil)
        }
    }

    public func fetchAlbums(
        page: Int = 1,
        perPage: Int = 100,
        bypassRateLimit: Bool = false
    ) async throws -> [FlickrAlbum] {
        let userID = try resolvedUserID()
        FlickrLog.info("fetchAlbums page=\(page) user_id=\(userID) bypassRateLimit=\(bypassRateLimit)")
        return try await call(
            method: "flickr.photosets.getList",
            params: [
                "user_id": userID,
                "page": String(page),
                "per_page": String(perPage)
            ],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parseAlbums(json)
        }
    }

    public func fetchAlbumPhotos(
        photosetId: String,
        albumTitle: String? = nil,
        page: Int = 1,
        perPage: Int = 50,
        bypassRateLimit: Bool = false
    ) async throws -> PhotoPage {
        try await call(
            method: "flickr.photosets.getPhotos",
            params: [
                "photoset_id": photosetId,
                "page": String(page),
                "per_page": String(perPage),
                "extras": photoExtras
            ],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parseAlbumPhotoPage(json, albumId: photosetId, albumTitle: albumTitle)
        }
    }

    /// Albums (photosets) a photo belongs to.
    public func fetchPhotoContexts(
        photoID: String,
        bypassRateLimit: Bool = true
    ) async throws -> [PhotoAlbumMembership] {
        try await call(
            method: "flickr.photos.getAllContexts",
            params: ["photo_id": photoID],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parsePhotoContexts(json)
        }
    }

    /// Camera / EXIF details. User-initiated calls may bypass the metadata rate limit.
    public func fetchPhotoExif(photoID: String, bypassRateLimit: Bool = true) async throws -> PhotoExifDetails {
        try await call(
            method: "flickr.photos.getExif",
            params: ["photo_id": photoID],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parseExif(json)
        }
    }

    /// Full photo record including location when geotagged.
    public func fetchPhotoInfo(photoID: String, bypassRateLimit: Bool = true) async throws -> FlickrPhoto {
        try await call(
            method: "flickr.photos.getInfo",
            params: ["photo_id": photoID],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parsePhotoInfo(json)
        }
    }

    /// Comment / meta permission integers used by setPerms (keep existing when only changing visibility).
    public struct PhotoPermissions: Sendable, Equatable {
        public var isPublic: Bool
        public var isFriend: Bool
        public var isFamily: Bool
        public var permComment: Int
        public var permAddMeta: Int
    }

    public func fetchPhotoPerms(photoID: String, bypassRateLimit: Bool = true) async throws -> PhotoPermissions {
        try await call(
            method: "flickr.photos.getPerms",
            params: ["photo_id": photoID],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parsePhotoPerms(json)
        }
    }

    /// Requires OAuth `write` permission.
    public func setPhotoPerms(
        photoID: String,
        isPublic: Bool,
        isFriend: Bool,
        isFamily: Bool,
        permComment: Int,
        permAddMeta: Int,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photos.setPerms",
            params: [
                "photo_id": photoID,
                "is_public": isPublic ? "1" : "0",
                "is_friend": isFriend ? "1" : "0",
                "is_family": isFamily ? "1" : "0",
                "perm_comment": String(permComment),
                "perm_addmeta": String(permAddMeta)
            ],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    /// Returns the permission granted for the current access token (`read` / `write` / `delete`).
    public func checkTokenPermission(bypassRateLimit: Bool = true) async throws -> FlickrOAuthPermission {
        try await call(
            method: "flickr.auth.oauth.checkToken",
            params: [:],
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parseOAuthPermission(json)
        }
    }

    /// Creates a photoset with `primaryPhotoID` as the first (required) member. OAuth `write`.
    public func createAlbum(
        title: String,
        primaryPhotoID: String,
        description: String? = nil,
        bypassRateLimit: Bool = true
    ) async throws -> FlickrAlbum {
        var params: [String: String] = [
            "title": title,
            "primary_photo_id": primaryPhotoID
        ]
        if let description, !description.isEmpty {
            params["description"] = description
        }
        return try await call(
            method: "flickr.photosets.create",
            params: params,
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { json in
            try Self.parseCreatedAlbum(json, title: title)
        }
    }

    /// Requires OAuth `write` permission.
    public func addPhotoToAlbum(
        photosetID: String,
        photoID: String,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photosets.addPhoto",
            params: [
                "photoset_id": photosetID,
                "photo_id": photoID
            ],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    /// Requires OAuth `write` permission.
    public func removePhotoFromAlbum(
        photosetID: String,
        photoID: String,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photosets.removePhoto",
            params: [
                "photoset_id": photosetID,
                "photo_id": photoID
            ],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    /// Space-delimited tags; quote multi-word values. Requires OAuth `write`.
    public func addTags(
        photoID: String,
        tags: String,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photos.addTags",
            params: [
                "photo_id": photoID,
                "tags": tags
            ],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    /// `tagID` is the Flickr tag id from getInfo (not the raw tag string). Requires OAuth `write`.
    public func removeTag(
        tagID: String,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photos.removeTag",
            params: ["tag_id": tagID],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    /// Permanently deletes a photo. Requires OAuth `delete` permission.
    public func deletePhoto(
        photoID: String,
        bypassRateLimit: Bool = true
    ) async throws {
        try await call(
            method: "flickr.photos.delete",
            params: ["photo_id": photoID],
            httpMethod: "POST",
            bypassRateLimit: bypassRateLimit
        ) { _ in () }
    }

    // MARK: - Internal

    private func call<T>(
        method: String,
        params: [String: String],
        httpMethod: String = "GET",
        bypassRateLimit: Bool = false,
        decode: (Any) throws -> T
    ) async throws -> T {
        guard credentials.isConfigured else { throw FlickrError.notConfigured }
        guard let token = accessToken, token.isValid else { throw FlickrError.notAuthenticated }

        if !bypassRateLimit {
            await rateLimiter.waitIfNeeded()
        }

        var requestParams = params
        requestParams["method"] = method
        requestParams["api_key"] = credentials.apiKey
        requestParams["format"] = "json"
        requestParams["nojsoncallback"] = "1"

        let verb = httpMethod.uppercased()
        let header = OAuthSigner.signedAuthorizationHeader(
            method: verb,
            url: Self.restURL,
            consumerKey: credentials.apiKey,
            consumerSecret: credentials.apiSecret,
            token: token.token,
            tokenSecret: token.tokenSecret,
            requestParams: requestParams
        )

        var request: URLRequest
        if verb == "POST" {
            request = URLRequest(url: Self.restURL)
            request.httpMethod = "POST"
            request.setValue(header, forHTTPHeaderField: "Authorization")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let body = requestParams.keys.sorted().map { key in
                let value = requestParams[key] ?? ""
                return "\(OAuthSigner.percentEncode(key))=\(OAuthSigner.percentEncode(value))"
            }.joined(separator: "&")
            request.httpBody = Data(body.utf8)
            FlickrLog.debug("REST POST \(method)")
        } else {
            var comps = URLComponents(url: Self.restURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = requestParams.keys.sorted().map {
                URLQueryItem(name: $0, value: requestParams[$0])
            }
            guard let url = comps.url else {
                throw FlickrError.decoding("Bad REST URL")
            }
            request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(header, forHTTPHeaderField: "Authorization")
            FlickrLog.debug("REST \(method) → \(url.absoluteString)")
        }

        let (data, response) = try await session.data(for: request)
        let bodyPreview = String(data: data, encoding: .utf8).map { String($0.prefix(500)) } ?? ""
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            FlickrLog.error("HTTP \(http.statusCode) for \(method): \(bodyPreview)")
            throw FlickrError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }

        let obj = try JSONSerialization.jsonObject(with: data)
        if let dict = obj as? [String: Any],
           let stat = dict["stat"] as? String,
           stat == "fail" {
            let code = dict["code"] as? Int ?? -1
            let message = dict["message"] as? String ?? "Unknown"
            FlickrLog.error("Flickr \(method) failed code=\(code) message=\(message) body=\(bodyPreview)")
            throw FlickrError.api(code: code, message: message)
        }
        FlickrLog.info("REST \(method) OK (\(data.count) bytes)")
        return try decode(obj)
    }

    // MARK: - Parsing

    private static let takenFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static func parsePhotoPage(_ json: Any, albumId: String?) throws -> PhotoPage {
        guard let root = json as? [String: Any],
              let photos = root["photos"] as? [String: Any],
              let list = photos["photo"] as? [[String: Any]] else {
            throw FlickrError.decoding("photos.photo")
        }
        let page = intValue(photos["page"]) ?? 1
        let pages = intValue(photos["pages"]) ?? 1
        let perPage = intValue(photos["perpage"]) ?? list.count
        let total = intValue(photos["total"]) ?? list.count
        let mapped = list.map { item in
            parsePhoto(item, albumId: nil, albumIndex: nil, inPhotostream: true)
        }
        return PhotoPage(photos: mapped, page: page, pages: pages, perPage: perPage, total: total)
    }

    private static func parseAlbumPhotoPage(
        _ json: Any,
        albumId: String,
        albumTitle: String?
    ) throws -> PhotoPage {
        guard let root = json as? [String: Any],
              let photoset = root["photoset"] as? [String: Any],
              let list = photoset["photo"] as? [[String: Any]] else {
            throw FlickrError.decoding("photoset.photo")
        }
        let page = intValue(photoset["page"]) ?? 1
        let pages = intValue(photoset["pages"]) ?? 1
        let perPage = intValue(photoset["perpage"]) ?? list.count
        let total = intValue(photoset["total"]) ?? list.count
        let offset = (page - 1) * perPage
        let title = albumTitle ?? contentString(photoset["title"])
        let mapped = list.enumerated().map { idx, item in
            parsePhoto(
                item,
                albumId: albumId,
                albumIndex: offset + idx,
                albumTitle: title,
                inPhotostream: false
            )
        }
        return PhotoPage(photos: mapped, page: page, pages: pages, perPage: perPage, total: total)
    }

    private static func parseOAuthPermission(_ json: Any) throws -> FlickrOAuthPermission {
        guard let root = json as? [String: Any] else {
            throw FlickrError.decoding("oauth.checkToken")
        }
        let container = (root["oauth"] as? [String: Any]) ?? (root["auth"] as? [String: Any])
        guard let container else {
            throw FlickrError.decoding("oauth.checkToken.oauth")
        }
        let raw: String?
        if let perms = container["perms"] as? [String: Any] {
            raw = perms["_content"] as? String
        } else {
            raw = container["perms"] as? String
        }
        guard let raw, let permission = FlickrOAuthPermission(rawValue: raw.lowercased()) else {
            throw FlickrError.decoding("oauth.checkToken.perms")
        }
        return permission
    }

    private static func parsePhotoContexts(_ json: Any) throws -> [PhotoAlbumMembership] {
        guard let root = json as? [String: Any] else {
            throw FlickrError.decoding("getAllContexts")
        }
        let sets: [[String: Any]]
        if let list = root["set"] as? [[String: Any]] {
            sets = list
        } else if let one = root["set"] as? [String: Any] {
            sets = [one]
        } else {
            sets = []
        }
        return sets.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let title = (item["title"] as? String) ?? ""
            return PhotoAlbumMembership(id: id, title: title)
        }
    }

    private static func parseAlbums(_ json: Any) throws -> [FlickrAlbum] {
        guard let root = json as? [String: Any],
              let photosets = root["photosets"] as? [String: Any],
              let list = photosets["photoset"] as? [[String: Any]] else {
            throw FlickrError.decoding("photosets.photoset")
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let titleObj = item["title"] as? [String: Any]
            let title = (titleObj?["_content"] as? String) ?? (item["title"] as? String) ?? id
            let count = intValue(item["photos"]) ?? intValue(item["count_photos"]) ?? 0
            let dateUpdated: Date?
            if let seconds = intValue(item["date_update"]), seconds > 0 {
                dateUpdated = Date(timeIntervalSince1970: TimeInterval(seconds))
            } else {
                dateUpdated = nil
            }
            return FlickrAlbum(
                id: id,
                title: title,
                photoCount: count,
                dateUpdated: dateUpdated
            )
        }
        .sorted(by: FlickrAlbum.recencyDescending)
    }

    private static func parseCreatedAlbum(_ json: Any, title: String) throws -> FlickrAlbum {
        guard let root = json as? [String: Any],
              let photoset = root["photoset"] as? [String: Any],
              let id = photoset["id"] as? String else {
            throw FlickrError.decoding("photosets.create")
        }
        return FlickrAlbum(id: id, title: title, photoCount: 1)
    }

    private static func parsePhotoPerms(_ json: Any) throws -> PhotoPermissions {
        guard let root = json as? [String: Any],
              let perms = root["perms"] as? [String: Any] else {
            throw FlickrError.decoding("perms")
        }
        return PhotoPermissions(
            isPublic: flag(perms["ispublic"]),
            isFriend: flag(perms["isfriend"]),
            isFamily: flag(perms["isfamily"]),
            permComment: intValue(perms["permcomment"]) ?? 3,
            permAddMeta: intValue(perms["permaddmeta"]) ?? 2
        )
    }

    private static func parsePhoto(
        _ item: [String: Any],
        albumId: String?,
        albumIndex: Int?,
        albumTitle: String? = nil,
        inPhotostream: Bool
    ) -> FlickrPhoto {
        let id = (item["id"] as? String) ?? ""
        let title = (item["title"] as? String) ?? ""
        let isPublic = flag(item["ispublic"])
        let isFriend = flag(item["isfriend"])
        let isFamily = flag(item["isfamily"])
        var dateTaken: Date?
        if let taken = item["datetaken"] as? String {
            dateTaken = takenFormatter.date(from: taken)
        }
        var dateUpload: Date?
        if let upload = item["dateupload"] as? String, let ts = TimeInterval(upload) {
            dateUpload = Date(timeIntervalSince1970: ts)
        } else if let uploadNum = item["dateupload"] as? Int {
            dateUpload = Date(timeIntervalSince1970: TimeInterval(uploadNum))
        }
        var lastUpdate: Date?
        if let update = item["lastupdate"] as? String, let ts = TimeInterval(update) {
            lastUpdate = Date(timeIntervalSince1970: ts)
        } else if let updateNum = item["lastupdate"] as? Int {
            lastUpdate = Date(timeIntervalSince1970: TimeInterval(updateNum))
        }

        let description = contentString(item["description"])
        let tags = splitTags(item["tags"] as? String)
        let machineTags = splitTags(item["machine_tags"] as? String)
        var memberships: [PhotoAlbumMembership] = []
        if let albumId {
            memberships = [PhotoAlbumMembership(id: albumId, title: albumTitle ?? "")]
            // Photoset/photostream lists only prove this one membership. Full album set requires
            // getAllContexts — never mark albumContextsFetched from list sync alone.
        }

        return FlickrPhoto(
            id: id,
            title: title,
            isPublic: isPublic,
            isFriend: isFriend,
            isFamily: isFamily,
            dateTaken: dateTaken,
            dateUpload: dateUpload,
            urlH: item["url_h"] as? String,
            urlK: item["url_k"] as? String,
            urlB: item["url_b"] as? String,
            urlC: item["url_c"] as? String,
            albumId: albumId,
            albumIndex: albumIndex,
            albumTitle: albumTitle,
            albumMemberships: memberships,
            albumContextsFetched: false,
            inPhotostream: inPhotostream,
            photoDescription: description,
            tags: tags,
            machineTags: machineTags,
            latitude: {
                let lat = doubleValue(item["latitude"])
                let lon = doubleValue(item["longitude"])
                if let lat, let lon, lat == 0, lon == 0 { return nil as Double? }
                return lat
            }(),
            longitude: {
                let lat = doubleValue(item["latitude"])
                let lon = doubleValue(item["longitude"])
                if let lat, let lon, lat == 0, lon == 0 { return nil as Double? }
                return lon
            }(),
            geoAccuracy: intValue(item["accuracy"]),
            views: intValue(item["views"]),
            license: intValue(item["license"]),
            media: item["media"] as? String,
            lastUpdate: lastUpdate
        )
    }

    private static func parsePhotoInfo(_ json: Any) throws -> FlickrPhoto {
        guard let root = json as? [String: Any],
              let photo = root["photo"] as? [String: Any],
              let id = photo["id"] as? String else {
            throw FlickrError.decoding("photo.getInfo")
        }

        let title = contentString(photo["title"]) ?? ""
        let description = contentString(photo["description"])
        let dates = photo["dates"] as? [String: Any]
        var dateTaken: Date?
        if let taken = dates?["taken"] as? String {
            dateTaken = takenFormatter.date(from: taken)
        }
        var dateUpload: Date?
        if let posted = dates?["posted"] as? String, let ts = TimeInterval(posted) {
            dateUpload = Date(timeIntervalSince1970: ts)
        }
        var lastUpdate: Date?
        if let updated = dates?["lastupdate"] as? String, let ts = TimeInterval(updated) {
            lastUpdate = Date(timeIntervalSince1970: ts)
        }

        let visibility = photo["visibility"] as? [String: Any]
        let isPublic = flag(visibility?["ispublic"] ?? photo["ispublic"])
        let isFriend = flag(visibility?["isfriend"] ?? photo["isfriend"])
        let isFamily = flag(visibility?["isfamily"] ?? photo["isfamily"])

        var tagDetails: [PhotoTag] = []
        if let tagsRoot = photo["tags"] as? [String: Any] {
            let tagList: [[String: Any]]
            if let list = tagsRoot["tag"] as? [[String: Any]] {
                tagList = list
            } else if let one = tagsRoot["tag"] as? [String: Any] {
                tagList = [one]
            } else {
                tagList = []
            }
            for tag in tagList {
                let raw = (tag["raw"] as? String) ?? (tag["_content"] as? String) ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let tagID = (tag["id"] as? String) ?? ""
                guard !tagID.isEmpty else { continue }
                tagDetails.append(
                    PhotoTag(
                        id: tagID,
                        raw: trimmed,
                        isMachineTag: flag(tag["machine_tag"])
                    )
                )
            }
        }
        let tags = tagDetails.filter { !$0.isMachineTag }.map(\.raw)
        let machineTags = tagDetails.filter(\.isMachineTag).map(\.raw)

        let location = photo["location"] as? [String: Any]
        let latitude = doubleValue(location?["latitude"]) ?? doubleValue(photo["latitude"])
        let longitude = doubleValue(location?["longitude"]) ?? doubleValue(photo["longitude"])
        let accuracy = intValue(location?["accuracy"]) ?? intValue(photo["accuracy"])

        return FlickrPhoto(
            id: id,
            title: title,
            isPublic: isPublic,
            isFriend: isFriend,
            isFamily: isFamily,
            dateTaken: dateTaken,
            dateUpload: dateUpload,
            photoDescription: description,
            tags: tags,
            machineTags: machineTags,
            tagDetails: tagDetails,
            latitude: latitude,
            longitude: longitude,
            geoAccuracy: accuracy,
            views: intValue(photo["views"]),
            license: intValue(photo["license"]),
            media: photo["media"] as? String,
            lastUpdate: lastUpdate
        )
    }

    private static func parseExif(_ json: Any) throws -> PhotoExifDetails {
        guard let root = json as? [String: Any],
              let photo = root["photo"] as? [String: Any] else {
            throw FlickrError.decoding("photo.exif")
        }
        let camera = (photo["camera"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = photo["exif"] as? [[String: Any]] ?? []
        var byTag: [String: String] = [:]
        for entry in entries {
            let tag = (entry["tag"] as? String) ?? ""
            let label = (entry["label"] as? String) ?? tag
            let raw = contentString(entry["raw"]) ?? contentString(entry["clean"])
            guard let raw, !raw.isEmpty else { continue }
            byTag[tag] = raw
            byTag[label] = raw
        }

        func first(_ keys: String...) -> String? {
            for key in keys {
                if let value = byTag[key], !value.isEmpty { return value }
            }
            return nil
        }

        let make = first("Make", "make")
        let model = first("Model", "model")
        var cameraLabel = camera.flatMap { $0.isEmpty ? nil : $0 }
        if cameraLabel == nil {
            let parts = [make, model].compactMap { $0 }
            if !parts.isEmpty {
                cameraLabel = parts.joined(separator: " ")
            }
        }

        return PhotoExifDetails(
            camera: cameraLabel,
            lens: first("Lens", "LensModel", "Lens Model"),
            focalLength: first("FocalLength", "Focal Length"),
            aperture: first("FNumber", "Aperture", "ApertureValue"),
            exposure: first("ExposureTime", "Exposure", "Exposure Time"),
            iso: first("ISO", "ISOSpeedRatings", "ISO Speed")
        )
    }

    private static func contentString(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let dict = value as? [String: Any], let content = dict["_content"] as? String {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static func splitTags(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func flag(_ value: Any?) -> Bool {
        if let i = value as? Int { return i == 1 }
        if let s = value as? String { return s == "1" }
        if let b = value as? Bool { return b }
        return false
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let s = value as? String { return Int(s) }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let parsed = Double(trimmed) else { return nil }
            return parsed
        }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}

public struct PhotoExifDetails: Sendable, Equatable {
    public var camera: String?
    public var lens: String?
    public var focalLength: String?
    public var aperture: String?
    public var exposure: String?
    public var iso: String?

    public init(
        camera: String? = nil,
        lens: String? = nil,
        focalLength: String? = nil,
        aperture: String? = nil,
        exposure: String? = nil,
        iso: String? = nil
    ) {
        self.camera = camera
        self.lens = lens
        self.focalLength = focalLength
        self.aperture = aperture
        self.exposure = exposure
        self.iso = iso
    }
}
