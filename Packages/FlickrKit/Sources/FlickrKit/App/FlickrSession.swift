import Foundation
import Combine

@MainActor
public final class FlickrSession: ObservableObject {
    @Published public private(set) var isSignedIn: Bool = false
    @Published public private(set) var username: String?
    @Published public private(set) var albums: [FlickrAlbum] = []
    /// Permission granted for the current OAuth token (`nil` until checked or signed out).
    @Published public private(set) var oauthPermission: FlickrOAuthPermission?
    @Published public var authStatus: String?

    /// Album/privacy/tag edits need `write` or `delete`.
    public var canEditOnFlickr: Bool {
        oauthPermission == .write || oauthPermission == .delete
    }

    public let credentials: FlickrCredentials
    public let settingsStore: SettingsStore
    public let metadata: PhotoMetadataStore
    public let imageCache: ImageCache
    public let oauth: FlickrOAuth
    public let tokenStore: KeychainTokenStore

    private let api: FlickrAPIClient
    public let syncService: PhotoSyncService
    public private(set) var slideshow: SlideshowEngine?

    private var pendingRequestToken: OAuthRequestToken?

    public init(
        credentials: FlickrCredentials = .fromBundle(),
        supportDirectory: URL,
        tokenStore: KeychainTokenStore = .shared
    ) throws {
        self.credentials = credentials
        self.tokenStore = tokenStore
        self.oauth = FlickrOAuth(credentials: credentials)

        FlickrLog.configure(supportDirectory: supportDirectory)

        let metaDir = supportDirectory.appendingPathComponent("Metadata", isDirectory: true)
        let imageDir = supportDirectory.appendingPathComponent("Images", isDirectory: true)
        let settingsDir = supportDirectory.appendingPathComponent("Settings", isDirectory: true)

        self.metadata = try PhotoMetadataStore.open(directory: metaDir)
        self.settingsStore = SettingsStore(directory: settingsDir)
        self.imageCache = try ImageCache(
            directory: imageDir,
            metadata: metadata,
            budgetBytes: settingsStore.settings.cacheBudgetBytes,
            minimumRetention: settingsStore.settings.cacheMinimumRetention
        )

        // Load once; keep any normalization in memory only so launch doesn't write the keychain
        // (a second SecItem call is what triggers the duplicate macOS password prompt).
        let token = tokenStore.load()?.normalized()
        self.api = FlickrAPIClient(credentials: credentials, accessToken: token)
        self.syncService = PhotoSyncService(api: api, metadata: metadata)
        self.isSignedIn = token?.isValid == true
        self.username = token?.username ?? token?.fullname
        FlickrLog.info(
            "Session start signedIn=\(isSignedIn) nsid=\(token?.userNSID ?? "nil") apiKeyConfigured=\(credentials.isConfigured) log=\(FlickrLog.logFilePath)"
        )

        Task {
            self.albums = await metadata.getAlbums().sorted(by: FlickrAlbum.recencyDescending)
            await self.expandCacheBudgetTowardFreeSpaceIfNeeded()
            await self.refreshOAuthPermission()
        }
    }

    public var logFilePath: String { FlickrLog.logFilePath }

    public struct CacheUsage: Sendable, Equatable {
        public var usedBytes: Int64
        public var fileCount: Int
        public var budgetBytes: Int64
        public var remainingBudgetBytes: Int64
        public var reclaimableBytes: Int64
        public var volumeAvailableBytes: Int64?
        public var projectedVolumeFreeWhenFullBytes: Int64?

        public var summary: String {
            var lines: [String] = [
                "\(ByteFormat.string(bytes: usedBytes)) used of \(ByteFormat.string(bytes: budgetBytes)) (\(fileCount) images)"
            ]
            if remainingBudgetBytes > 0 {
                lines.append("\(ByteFormat.string(bytes: remainingBudgetBytes)) left before cache is full")
            } else {
                lines.append("Cache budget is full")
            }
            if let projected = projectedVolumeFreeWhenFullBytes {
                lines.append("About \(ByteFormat.string(bytes: projected)) free on disk once cache is full")
            } else if let volume = volumeAvailableBytes {
                lines.append("\(ByteFormat.string(bytes: volume)) free on disk now")
            }
            if let volume = volumeAvailableBytes, volume > 0, budgetBytes > 0 {
                let pct = Int((Double(budgetBytes) / Double(volume + usedBytes)) * 100.0)
                lines.append("Budget is \(pct)% of (free disk + current cache)")
            }
            if reclaimableBytes > 0 {
                lines.append("\(ByteFormat.string(bytes: reclaimableBytes)) reclaimable (older than min. age)")
            } else if usedBytes > 0 {
                lines.append("Nothing reclaimable yet under min. cache age")
            }
            return lines.joined(separator: "\n")
        }
    }

    public func cacheUsage() async -> CacheUsage {
        let snap = await imageCache.usageSnapshot()
        return CacheUsage(
            usedBytes: snap.usedBytes,
            fileCount: snap.fileCount,
            budgetBytes: snap.budgetBytes,
            remainingBudgetBytes: snap.remainingBudgetBytes,
            reclaimableBytes: snap.reclaimableBytes,
            volumeAvailableBytes: snap.volumeAvailableBytes,
            projectedVolumeFreeWhenFullBytes: snap.projectedVolumeFreeWhenFullBytes
        )
    }

    /// Grow the cache budget to the configured % of free disk when still on the old 1 GB default (or when asked).
    @discardableResult
    public func expandCacheBudgetTowardFreeSpaceIfNeeded(force: Bool = false) async -> Int64 {
        let snap = await imageCache.usageSnapshot()
        var s = settingsStore.settings
        s.normalizeDwell()
        let isLegacyDefault = s.cacheBudgetBytes == AppSettings.legacyDefaultCacheBudgetBytes
        #if os(macOS)
        // First-run / leftover 1 GB: pick the % of free disk that sizes the cache near 2 GB.
        if isLegacyDefault {
            s.cacheFreeSpacePercent = AppSettings.percentTowardTargetBudget(
                volumeAvailableBytes: snap.volumeAvailableBytes
            )
        }
        #endif
        let suggested = AppSettings.suggestedCacheBudgetBytes(
            volumeAvailableBytes: snap.volumeAvailableBytes,
            freeSpacePercent: s.cacheFreeSpacePercent
        )
        if force {
            // Apply the configured free-space percent even when shrinking.
        } else if isLegacyDefault, suggested > s.cacheBudgetBytes {
            // Auto-migrate leftover 1 GB defaults upward once.
        } else {
            return s.cacheBudgetBytes
        }
        FlickrLog.info(
            "Setting cache budget from \(s.cacheBudgetBytes) to \(suggested) (~\(s.cacheFreeSpacePercent)% of free disk)"
        )
        s.cacheBudgetBytes = suggested
        settingsStore.settings = s
        await imageCache.setBudgetBytes(suggested)
        return suggested
    }

    public func useRecommendedCacheBudget() async {
        _ = await expandCacheBudgetTowardFreeSpaceIfNeeded(force: true)
    }

    public func clearImageCache() async {
        do {
            try await imageCache.clearAll()
            try await metadata.clearHidden()
            authStatus = "Image cache cleared (hidden photos forgotten)."
            FlickrLog.info("clearImageCache OK (hidden list cleared; playback resume cleared)")
            // Cache wipe resets ordered playback to the start of the current library.
            if let slideshow {
                await slideshow.updateSettings(settingsStore.settings, resetPlaybackPosition: true)
            } else if settingsStore.settings.orderedResumePhotoID != nil {
                var s = settingsStore.settings
                s.orderedResumePhotoID = nil
                settingsStore.settings = s
            }
        } catch {
            authStatus = error.localizedDescription
            FlickrLog.error("clearImageCache failed: \(error.localizedDescription)")
        }
    }

    public static func defaultSupportDirectory(appName: String = "FLICKR") -> URL {
        // tvOS disallows creating folders under Application Support in many cases;
        // Caches is the supported writable location for app data on Apple TV.
        #if os(tvOS)
        let directory: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
        #endif
        let base = FileManager.default.urls(for: directory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent(appName, isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    public func beginOAuth(
        callback: String,
        permissions: FlickrOAuthPermission = .read
    ) async throws -> URL {
        guard credentials.isConfigured else { throw FlickrError.notConfigured }
        let request = try await oauth.fetchRequestToken(callback: callback, permissions: permissions)
        pendingRequestToken = request
        return request.authorizationURL
    }

    public func completeOAuth(verifier: String) async throws {
        guard let pending = pendingRequestToken else {
            throw FlickrError.oauth("No pending request token")
        }
        let access = try await oauth.exchangeAccessToken(requestToken: pending, verifier: verifier).normalized()
        try tokenStore.save(access)
        await api.setAccessToken(access)
        isSignedIn = true
        username = access.username ?? access.fullname
        pendingRequestToken = nil
        authStatus = "Signed in as \(username ?? access.userNSID ?? "Flickr user")"
        FlickrLog.info("Sign-in complete nsid=\(access.userNSID ?? "nil")")
        await refreshOAuthPermission()
    }

    public func completeOAuth(callbackURL: URL) async throws {
        guard let verifier = FlickrOAuth.verifier(fromCallbackURL: callbackURL) else {
            throw FlickrError.oauth("Missing oauth_verifier in callback")
        }
        try await completeOAuth(verifier: verifier)
    }

    public func signOut() async {
        tokenStore.clear()
        await api.setAccessToken(nil)
        isSignedIn = false
        username = nil
        oauthPermission = nil
        slideshow?.stop()
        slideshow = nil
    }

    /// Asks Flickr what permission the current token has (`read` / `write` / `delete`).
    public func refreshOAuthPermission() async {
        guard isSignedIn else {
            oauthPermission = nil
            return
        }
        do {
            let permission = try await api.checkTokenPermission(bypassRateLimit: true)
            oauthPermission = permission
            FlickrLog.info("OAuth permission=\(permission.rawValue)")
            if permission == .read {
                authStatus = "Signed in with read-only access. Sign out and sign in again, approving write access, to edit albums/privacy/tags."
            }
        } catch {
            FlickrLog.error("OAuth permission check failed: \(error.localizedDescription)")
        }
    }

    public func refreshAlbums() async {
        guard !settingsStore.settings.testMode else {
            authStatus = "Turn off test mode to refresh albums from Flickr."
            FlickrLog.info("refreshAlbums skipped — test mode")
            return
        }
        guard isSignedIn else {
            authStatus = "Sign in to refresh albums."
            return
        }
        authStatus = "Refreshing albums…"
        do {
            let result = try await syncService.refreshAlbumList(settings: settingsStore.settings)
            albums = await metadata.getAlbums().sorted(by: FlickrAlbum.recencyDescending)
            switch result {
            case .fetchedAlbums(let count):
                authStatus = "Loaded \(count) album\(count == 1 ? "" : "s") (newest used first)."
                FlickrLog.info("refreshAlbums OK count=\(count)")
            default:
                authStatus = "Albums updated (\(albums.count))."
                FlickrLog.info("refreshAlbums finished albums=\(albums.count)")
            }
        } catch {
            authStatus = error.localizedDescription
            FlickrLog.error("refreshAlbums failed: \(error.localizedDescription)")
        }
    }

    /// Reloads albums from disk (e.g. after an add bumps last-used order).
    public func reloadAlbumsFromStore() async {
        albums = await metadata.getAlbums().sorted(by: FlickrAlbum.recencyDescending)
    }

    /// Moves an album to the top of the list after the user adds a photo to it.
    public func promoteAlbumToTop(_ album: FlickrAlbum) async {
        var promoted = album
        promoted.lastUsedAt = Date()
        try? await metadata.touchAlbum(
            id: promoted.id,
            at: promoted.lastUsedAt ?? Date(),
            insertingIfNeeded: promoted
        )

        var list = albums
        list.removeAll { $0.id == promoted.id }
        list.insert(promoted, at: 0)
        // Keep store order identical so the next photo's Add list matches.
        try? await metadata.replaceAlbumsKeepingOrder(list)
        albums = list
        FlickrLog.info("Promoted album “\(promoted.title)” to top of album list")
    }

    public func makeSlideshow() -> SlideshowEngine {
        let engine = SlideshowEngine(
            metadata: metadata,
            imageCache: imageCache,
            syncService: settingsStore.settings.testMode ? nil : syncService,
            settingsStore: settingsStore
        )
        slideshow = engine
        return engine
    }

    public func applySettings() async {
        var s = settingsStore.settings
        s.normalizeDwell()
        settingsStore.settings = s
        await imageCache.setBudgetBytes(s.cacheBudgetBytes)
        await imageCache.setMinimumRetention(s.cacheMinimumRetention)
        try? await imageCache.purgeIneligible(
            privacyLevel: s.privacyLevel,
            exactPrivacyMatch: s.exactPrivacyMatch
        )
        await slideshow?.updateSettings(s)
    }
}
