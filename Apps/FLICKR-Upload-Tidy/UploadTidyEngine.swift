import Foundation
import FlickrKit

/// Finds the “Flicker Upload” album and removes any photo that also belongs to another album.
@MainActor
final class UploadTidyEngine: ObservableObject {
    static let targetAlbumTitle = FlickrAlbum.uploadInboxTitle
    /// Pace REST calls after the optional free burst.
    private static let minimumRequestInterval: TimeInterval = 2.0
    static let freeCallBurstLimit = 3500

    enum Phase: Equatable {
        case idle
        case signingIn
        case loadingAlbums
        case loadingPhotos
        case processing
        case done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isSignedIn = false
    @Published private(set) var username: String?
    @Published private(set) var statusLine = "Sign in with write access, then run Tidy."
    @Published private(set) var logLines: [String] = []
    @Published private(set) var processed = 0
    @Published private(set) var removed = 0
    @Published private(set) var kept = 0
    @Published private(set) var total = 0
    @Published private(set) var isRunning = false
    @Published private(set) var apiCallsUsed = 0
    /// When on, the first ``freeCallBurstLimit`` REST calls skip pacing; then 2s spacing applies.
    @Published var skipRateLimitForBurst: Bool = true {
        didSet { Task { await applyRateLimitConfig() } }
    }

    private let credentials: FlickrCredentials
    private let tokenStore: KeychainTokenStore
    private let oauth: FlickrOAuth
    private let rateLimiter: RateLimiter
    private let api: FlickrAPIClient
    private var pendingRequestToken: OAuthRequestToken?
    private var runTask: Task<Void, Never>?
    private var didLogPacingStart = false

    init() {
        let support = FlickrSession.defaultSupportDirectory(appName: "FLICKR-Upload-Tidy")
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
        self.isSignedIn = token?.isValid == true
        self.username = token?.username ?? token?.fullname
        if isSignedIn {
            statusLine = "Signed in as \(username ?? "Flickr user"). Ready to tidy."
        }
        appendLog("Log: \(FlickrLog.logFilePath)")
    }

    var credentialsConfigured: Bool { credentials.isConfigured }

    var rateLimitCaption: String {
        if skipRateLimitForBurst {
            return "First \(Self.freeCallBurstLimit) API calls are unpaced; then one every 2s."
        }
        return "REST calls are paced at one every 2s."
    }

    func signIn() async {
        guard credentialsConfigured else {
            phase = .failed("Add Flickr API key & secret in Config/Secrets.xcconfig.")
            statusLine = "API credentials missing."
            return
        }
        phase = .signingIn
        statusLine = "Opening Flickr authorization…"
        do {
            let request = try await oauth.fetchRequestToken(
                callback: "\(MacOAuthPresenter.callbackScheme)://oauth/callback",
                permissions: .write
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
            phase = .idle
            statusLine = "Signed in as \(username ?? "Flickr user"). Ready to tidy."
            appendLog("Signed in (nsid=\(access.userNSID ?? "nil"))")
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
        phase = .idle
        statusLine = "Signed out."
        appendLog("Signed out")
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        if case .processing = phase {
            phase = .idle
            statusLine = "Stopped. Removed \(removed) of \(processed) checked."
        }
    }

    func startTidy() {
        guard !isRunning else { return }
        guard isSignedIn else {
            statusLine = "Sign in first."
            return
        }
        runTask?.cancel()
        runTask = Task { await runTidy() }
    }

    private func applyRateLimitConfig() async {
        let free = skipRateLimitForBurst ? Self.freeCallBurstLimit : 0
        await rateLimiter.configure(
            minimumInterval: Self.minimumRequestInterval,
            freeCallAllowance: free
        )
    }

    private func runTidy() async {
        isRunning = true
        processed = 0
        removed = 0
        kept = 0
        total = 0
        apiCallsUsed = 0
        didLogPacingStart = false
        await rateLimiter.reset()
        await applyRateLimitConfig()
        if skipRateLimitForBurst {
            appendLog("Rate limit: first \(Self.freeCallBurstLimit) calls unpaced, then 2s")
        } else {
            appendLog("Rate limit: 2s between every call")
        }
        defer {
            isRunning = false
            runTask = nil
        }

        do {
            phase = .loadingAlbums
            statusLine = "Loading albums…"
            let album = try await findUploadAlbum()
            appendLog("Found album “\(album.title)” id=\(album.id) (\(album.photoCount) listed)")

            phase = .loadingPhotos
            statusLine = "Loading photos in “\(album.title)”…"
            let photos = try await loadAllAlbumPhotos(album: album)
            total = photos.count
            appendLog("Loaded \(photos.count) photo(s) from “\(album.title)”")

            phase = .processing
            for photo in photos {
                if Task.isCancelled { break }
                statusLine = "Checking \(processed + 1)/\(total)…"
                let memberships = try await api.fetchPhotoContexts(
                    photoID: photo.id,
                    bypassRateLimit: false
                )
                await refreshCallCountAndMaybeLogPacing()
                let otherAlbums = memberships.filter { $0.id != album.id }
                if otherAlbums.isEmpty {
                    kept += 1
                    appendLog("Keep \(photo.id) — only in “\(album.title)”")
                } else {
                    try await api.removePhotoFromAlbum(
                        photosetID: album.id,
                        photoID: photo.id,
                        bypassRateLimit: false
                    )
                    await refreshCallCountAndMaybeLogPacing()
                    removed += 1
                    let names = otherAlbums.map { $0.title.isEmpty ? $0.id : $0.title }.joined(separator: ", ")
                    appendLog("Removed \(photo.id) — also in: \(names)")
                }
                processed += 1
            }

            apiCallsUsed = await rateLimiter.callsUsed()
            if Task.isCancelled {
                phase = .idle
                statusLine = "Stopped. Removed \(removed); kept \(kept); checked \(processed)/\(total)."
            } else {
                phase = .done
                statusLine = "Done. Removed \(removed); left alone \(kept); checked \(processed)."
            }
        } catch is CancellationError {
            phase = .idle
            statusLine = "Cancelled."
        } catch {
            phase = .failed(error.localizedDescription)
            statusLine = error.localizedDescription
            appendLog("Failed: \(error.localizedDescription)")
        }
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

    private func findUploadAlbum() async throws -> FlickrAlbum {
        // Most libraries fit in one large page; page if needed.
        var page = 1
        var pages = 1
        repeat {
            let albums = try await api.fetchAlbums(page: page, perPage: 500, bypassRateLimit: false)
            await refreshCallCountAndMaybeLogPacing()
            if let match = albums.first(where: {
                $0.title.compare(Self.targetAlbumTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                return match
            }
            // fetchAlbums doesn't return page count; stop when a short page arrives.
            if albums.count < 500 {
                break
            }
            page += 1
            pages += 1
            if pages > 20 { break }
        } while true
        throw FlickrError.api(
            code: 1,
            message: "No album titled “\(Self.targetAlbumTitle)” was found."
        )
    }

    private func loadAllAlbumPhotos(album: FlickrAlbum) async throws -> [FlickrPhoto] {
        var all: [FlickrPhoto] = []
        var page = 1
        var pages = 1
        repeat {
            let batch = try await api.fetchAlbumPhotos(
                photosetId: album.id,
                albumTitle: album.title,
                page: page,
                perPage: 500,
                bypassRateLimit: false
            )
            await refreshCallCountAndMaybeLogPacing()
            all.append(contentsOf: batch.photos)
            pages = max(1, batch.pages)
            page += 1
            statusLine = "Loading photos… page \(min(page - 1, pages))/\(pages)"
        } while page <= pages
        // Unique by id in case of overlap.
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    private func appendLog(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        logLines.append("\(stamp)  \(line)")
        if logLines.count > 400 {
            logLines.removeFirst(logLines.count - 400)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
