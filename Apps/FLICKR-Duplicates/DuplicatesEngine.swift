import Foundation
import FlickrKit

/// Scans the photostream for same-shot duplicates and removes extras (soft or hard).
@MainActor
final class DuplicatesEngine: ObservableObject {
    private static let minimumRequestInterval: TimeInterval = 2.0
    static let freeCallBurstLimit = 3500

    enum Phase: Equatable {
        case idle
        case signingIn
        case scanning
        case fingerprinting
        case ready
        case removing
        case done
        case failed(String)
    }

    enum RemovalMode: String, CaseIterable, Identifiable {
        case soft
        case hard

        var id: String { rawValue }

        var title: String {
            switch self {
            case .soft: return "Soft — move to \(FlickrAlbum.toDeleteTitle)"
            case .hard: return "Hard — permanently delete"
            }
        }

        var oauthPermission: FlickrOAuthPermission {
            switch self {
            case .soft: return .write
            case .hard: return .delete
            }
        }
    }

    struct ReviewPhoto: Identifiable, Equatable {
        let photo: FlickrPhoto
        var markedForRemoval: Bool
        var id: String { photo.id }
    }

    struct ReviewGroup: Identifiable, Equatable {
        let clusterID: String
        var photos: [ReviewPhoto]
        var id: String { clusterID }

        var keepCount: Int { photos.filter { !$0.markedForRemoval }.count }
        var removeCount: Int { photos.filter(\.markedForRemoval).count }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isSignedIn = false
    @Published private(set) var username: String?
    @Published private(set) var tokenPermission: FlickrOAuthPermission?
    @Published private(set) var statusLine = "Sign in, then scan for duplicates."
    @Published private(set) var logLines: [String] = []
    @Published private(set) var scannedCount = 0
    @Published private(set) var candidatePhotoCount = 0
    @Published private(set) var fingerprinted = 0
    @Published private(set) var fingerprintTotal = 0
    @Published private(set) var groups: [ReviewGroup] = []
    @Published private(set) var removed = 0
    @Published private(set) var removeTotal = 0
    @Published private(set) var isRunning = false
    @Published private(set) var apiCallsUsed = 0
    @Published var removalMode: RemovalMode = .soft
    @Published var skipRateLimitForBurst: Bool = true {
        didSet { Task { await applyRateLimitConfig() } }
    }

    private let credentials: FlickrCredentials
    private let tokenStore: KeychainTokenStore
    private let oauth: FlickrOAuth
    private let rateLimiter: RateLimiter
    private let api: FlickrAPIClient
    private let urlSession: URLSession
    private var pendingRequestToken: OAuthRequestToken?
    private var runTask: Task<Void, Never>?
    private var didLogPacingStart = false
    private var toDeleteAlbumID: String?

    init() {
        let support = FlickrSession.defaultSupportDirectory(appName: "FLICKR-Duplicates")
        FlickrLog.configure(supportDirectory: support)

        self.credentials = .fromBundle()
        self.tokenStore = .shared
        self.oauth = FlickrOAuth(credentials: credentials)
        self.rateLimiter = RateLimiter(
            minimumInterval: Self.minimumRequestInterval,
            freeCallAllowance: Self.freeCallBurstLimit
        )
        let token = tokenStore.load()?.normalized()
        self.api = FlickrAPIClient(
            credentials: credentials,
            accessToken: token,
            rateLimiter: rateLimiter
        )
        self.urlSession = .shared
        self.isSignedIn = token?.isValid == true
        self.username = token?.username ?? token?.fullname
        if isSignedIn {
            statusLine = "Signed in as \(username ?? "Flickr user"). Ready to scan."
            Task { await refreshTokenPermission() }
        }
        appendLog("Log: \(FlickrLog.logFilePath)")
    }

    var credentialsConfigured: Bool { credentials.isConfigured }

    var markedRemovalCount: Int {
        groups.reduce(0) { $0 + $1.removeCount }
    }

    var rateLimitCaption: String {
        if skipRateLimitForBurst {
            return "First \(Self.freeCallBurstLimit) API calls are unpaced; then one every 2s."
        }
        return "REST calls are paced at one every 2s."
    }

    func signIn() async {
        await signIn(permission: removalMode.oauthPermission)
    }

    func signIn(permission: FlickrOAuthPermission) async {
        guard credentialsConfigured else {
            phase = .failed("Add Flickr API key & secret in Config/Secrets.xcconfig.")
            statusLine = "API credentials missing."
            return
        }
        phase = .signingIn
        statusLine = "Opening Flickr authorization (\(permission.rawValue))…"
        do {
            let request = try await oauth.fetchRequestToken(
                callback: "\(MacOAuthPresenter.callbackScheme)://oauth/callback",
                permissions: permission
            )
            pendingRequestToken = request
            let callback = try await MacOAuthPresenter.shared.authenticate(url: request.authorizationURL)
            guard let verifier = FlickrOAuth.verifier(fromCallbackURL: callback) else {
                throw FlickrError.oauth("Missing oauth_verifier in callback")
            }
            guard let pending = pendingRequestToken else {
                throw FlickrError.oauth("No pending request token")
            }
            let access = try await oauth.exchangeAccessToken(
                requestToken: pending,
                verifier: verifier
            ).normalized()
            try tokenStore.save(access)
            await api.setAccessToken(access)
            isSignedIn = true
            username = access.username ?? access.fullname
            pendingRequestToken = nil
            tokenPermission = permission
            phase = .idle
            statusLine = "Signed in as \(username ?? "Flickr user") (\(permission.rawValue)). Ready to scan."
            appendLog("Signed in perms=\(permission.rawValue) nsid=\(access.userNSID ?? "nil")")
        } catch {
            phase = .failed(error.localizedDescription)
            statusLine = error.localizedDescription
            appendLog("Sign-in failed: \(error.localizedDescription)")
        }
    }

    func signOut() async {
        stop()
        tokenStore.clear()
        await api.setAccessToken(nil)
        isSignedIn = false
        username = nil
        tokenPermission = nil
        groups = []
        phase = .idle
        statusLine = "Signed out."
        appendLog("Signed out")
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        if case .scanning = phase { phase = .idle }
        if case .fingerprinting = phase { phase = groups.isEmpty ? .idle : .ready }
        if case .removing = phase {
            phase = .ready
            statusLine = "Stopped. Removed \(removed) of \(removeTotal)."
        }
    }

    func startScan() {
        guard !isRunning else { return }
        guard isSignedIn else {
            statusLine = "Sign in first."
            return
        }
        runTask?.cancel()
        runTask = Task { await runScan() }
    }

    func startRemove() {
        guard !isRunning else { return }
        guard isSignedIn else {
            statusLine = "Sign in first."
            return
        }
        guard markedRemovalCount > 0 else {
            statusLine = "Nothing marked for removal."
            return
        }
        runTask?.cancel()
        runTask = Task { await runRemove() }
    }

    func toggleRemoval(groupID: String, photoID: String) {
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        guard let pi = groups[gi].photos.firstIndex(where: { $0.id == photoID }) else { return }
        groups[gi].photos[pi].markedForRemoval.toggle()
        // Keep at least one photo.
        if groups[gi].photos.allSatisfy(\.markedForRemoval) {
            groups[gi].photos[pi].markedForRemoval = false
        }
    }

    // MARK: - Scan

    private func runScan() async {
        isRunning = true
        scannedCount = 0
        candidatePhotoCount = 0
        fingerprinted = 0
        fingerprintTotal = 0
        groups = []
        apiCallsUsed = 0
        didLogPacingStart = false
        toDeleteAlbumID = nil
        await rateLimiter.reset()
        await applyRateLimitConfig()
        defer {
            isRunning = false
            runTask = nil
        }

        do {
            phase = .scanning
            statusLine = "Loading photostream…"
            let photos = try await loadAllPhotostreamPhotos()
            scannedCount = photos.count
            appendLog("Loaded \(photos.count) photostream photo(s)")

            let candidates = DuplicateDetector.candidateGroups(from: photos)
            candidatePhotoCount = candidates.reduce(0) { $0 + $1.count }
            appendLog("Candidate groups: \(candidates.count) (\(candidatePhotoCount) photos)")

            if candidates.isEmpty {
                phase = .done
                statusLine = "No duplicate candidates (same date taken + title)."
                return
            }

            phase = .fingerprinting
            var fingerprints: [String: UInt64] = [:]
            let toHash = candidates.flatMap { $0 }
            fingerprintTotal = toHash.count
            for photo in toHash {
                if Task.isCancelled { break }
                statusLine = "Fingerprinting \(fingerprinted + 1)/\(fingerprintTotal)…"
                if let hash = await fingerprint(photo) {
                    fingerprints[photo.id] = hash
                } else {
                    appendLog("Skip fingerprint \(photo.id) — no usable size URL or decode failed")
                }
                fingerprinted += 1
            }

            if Task.isCancelled {
                phase = .idle
                statusLine = "Scan stopped."
                return
            }

            let clusters = DuplicateDetector.confirmedClusters(
                candidateGroups: candidates,
                fingerprints: fingerprints
            )
            groups = clusters.map { cluster in
                ReviewGroup(
                    clusterID: cluster.id,
                    photos: cluster.photos.enumerated().map { index, photo in
                        ReviewPhoto(photo: photo, markedForRemoval: index > 0)
                    }
                )
            }
            appendLog("Confirmed duplicate groups: \(groups.count)")
            phase = .ready
            if groups.isEmpty {
                statusLine = "Candidates found, but none matched by image fingerprint."
            } else {
                statusLine = "Found \(groups.count) group(s). Review, then remove."
            }
        } catch is CancellationError {
            phase = .idle
            statusLine = "Cancelled."
        } catch {
            phase = .failed(error.localizedDescription)
            statusLine = error.localizedDescription
            appendLog("Scan failed: \(error.localizedDescription)")
        }
    }

    private func loadAllPhotostreamPhotos() async throws -> [FlickrPhoto] {
        var all: [FlickrPhoto] = []
        var page = 1
        var pages = 1
        repeat {
            if Task.isCancelled { throw CancellationError() }
            let batch = try await api.fetchPhotostream(
                page: page,
                perPage: 500,
                bypassRateLimit: false
            )
            await refreshCallCountAndMaybeLogPacing()
            all.append(contentsOf: batch.photos)
            pages = max(1, batch.pages)
            scannedCount = all.count
            statusLine = "Loading photostream… page \(min(page, pages))/\(pages)"
            page += 1
        } while page <= pages
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    private func fingerprint(_ photo: FlickrPhoto) async -> UInt64? {
        guard let url = ImageSizePicker.fingerprintURL(for: photo) else { return nil }
        do {
            let (data, response) = try await urlSession.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return try ImageFingerprint.dHash(from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Remove

    private func runRemove() async {
        isRunning = true
        removed = 0
        let targets = groups.flatMap { group in
            group.photos.filter(\.markedForRemoval).map(\.photo)
        }
        removeTotal = targets.count
        apiCallsUsed = 0
        didLogPacingStart = false
        await rateLimiter.reset()
        await applyRateLimitConfig()
        defer {
            isRunning = false
            runTask = nil
        }

        do {
            if removalMode == .hard {
                try await ensureDeletePermission()
            }
            phase = .removing
            for photo in targets {
                if Task.isCancelled { break }
                statusLine = "Removing \(removed + 1)/\(removeTotal)…"
                switch removalMode {
                case .soft:
                    try await softDelete(photoID: photo.id)
                    appendLog("Soft-deleted \(photo.id) → \(FlickrAlbum.toDeleteTitle)")
                case .hard:
                    try await api.deletePhoto(photoID: photo.id, bypassRateLimit: false)
                    await refreshCallCountAndMaybeLogPacing()
                    appendLog("Hard-deleted \(photo.id)")
                }
                removed += 1
                dropRemovedPhoto(id: photo.id)
            }

            if Task.isCancelled {
                phase = .ready
                statusLine = "Stopped. Removed \(removed) of \(removeTotal)."
            } else {
                phase = groups.isEmpty ? .done : .ready
                statusLine = "Done. Removed \(removed)."
            }
        } catch is CancellationError {
            phase = .ready
            statusLine = "Cancelled."
        } catch {
            phase = .failed(error.localizedDescription)
            statusLine = error.localizedDescription
            appendLog("Remove failed: \(error.localizedDescription)")
        }
    }

    private func ensureDeletePermission() async throws {
        if tokenPermission == .delete { return }
        let current = try await api.checkTokenPermission(bypassRateLimit: false)
        await refreshCallCountAndMaybeLogPacing()
        tokenPermission = current
        if current == .delete { return }
        appendLog("Token is \(current.rawValue); re-authorizing with delete…")
        await signIn(permission: .delete)
        guard tokenPermission == .delete else {
            throw FlickrError.oauth("Delete permission required for hard delete.")
        }
    }

    private func softDelete(photoID: String) async throws {
        let ensured = try await ensureToDeleteAlbum(primaryPhotoID: photoID)
        if !ensured.createdWithPrimary {
            do {
                try await api.addPhotoToAlbum(
                    photosetID: ensured.id,
                    photoID: photoID,
                    bypassRateLimit: false
                )
                await refreshCallCountAndMaybeLogPacing()
            } catch FlickrError.api(let code, _) where code == 1 || code == 3 {
                // Already in set — continue to privacy.
                await refreshCallCountAndMaybeLogPacing()
            }
        }
        let existing = try await api.fetchPhotoPerms(photoID: photoID, bypassRateLimit: false)
        await refreshCallCountAndMaybeLogPacing()
        let flags = PrivacyLevel.completelyPrivate.visibilityFlags
        try await api.setPhotoPerms(
            photoID: photoID,
            isPublic: flags.isPublic,
            isFriend: flags.isFriend,
            isFamily: flags.isFamily,
            permComment: existing.permComment,
            permAddMeta: existing.permAddMeta,
            bypassRateLimit: false
        )
        await refreshCallCountAndMaybeLogPacing()
    }

    private func ensureToDeleteAlbum(
        primaryPhotoID: String
    ) async throws -> (id: String, createdWithPrimary: Bool) {
        if let toDeleteAlbumID {
            return (toDeleteAlbumID, false)
        }

        var page = 1
        repeat {
            let albums = try await api.fetchAlbums(page: page, perPage: 500, bypassRateLimit: false)
            await refreshCallCountAndMaybeLogPacing()
            if let match = albums.first(where: { FlickrAlbum.titlesMatchToDelete($0.title) }) {
                toDeleteAlbumID = match.id
                return (match.id, false)
            }
            if albums.count < 500 { break }
            page += 1
            if page > 20 { break }
        } while true

        let created = try await api.createAlbum(
            title: FlickrAlbum.toDeleteTitle,
            primaryPhotoID: primaryPhotoID,
            description: "Photos marked for deletion from FLICKR.",
            bypassRateLimit: false
        )
        await refreshCallCountAndMaybeLogPacing()
        toDeleteAlbumID = created.id
        appendLog("Created album “\(FlickrAlbum.toDeleteTitle)” id=\(created.id)")
        return (created.id, true)
    }

    private func dropRemovedPhoto(id: String) {
        groups = groups.compactMap { group in
            var next = group
            next.photos.removeAll { $0.id == id }
            guard next.photos.count >= 2 else { return nil }
            // Ensure one keep remains.
            if next.photos.allSatisfy(\.markedForRemoval), let first = next.photos.indices.first {
                next.photos[first].markedForRemoval = false
            }
            return next
        }
    }

    private func refreshTokenPermission() async {
        guard isSignedIn else { return }
        do {
            tokenPermission = try await api.checkTokenPermission(bypassRateLimit: true)
        } catch {
            // Non-fatal — permission is rechecked before hard delete.
        }
    }

    private func applyRateLimitConfig() async {
        let free = skipRateLimitForBurst ? Self.freeCallBurstLimit : 0
        await rateLimiter.configure(
            minimumInterval: Self.minimumRequestInterval,
            freeCallAllowance: free
        )
    }

    private func refreshCallCountAndMaybeLogPacing() async {
        apiCallsUsed = await rateLimiter.callsUsed()
        guard skipRateLimitForBurst, !didLogPacingStart else { return }
        let remaining = await rateLimiter.freeCallsRemaining()
        if remaining == 0 {
            didLogPacingStart = true
            appendLog("Free burst exhausted — pacing at 2s/call from here")
        }
    }

    private func appendLog(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        logLines.append("\(stamp)  \(line)")
        if logLines.count > 500 {
            logLines.removeFirst(logLines.count - 500)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
