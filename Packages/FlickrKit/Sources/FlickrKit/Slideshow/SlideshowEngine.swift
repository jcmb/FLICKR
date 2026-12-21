import Foundation
import Combine

@MainActor
public final class SlideshowEngine: ObservableObject {
    public enum State: Equatable {
        case idle
        case playing
        case empty
    }

    /// While photo info is open, hold the current image for this long before allowing changes.
    public static let informationHoldSeconds: TimeInterval = 5 * 60
    /// How long the bottom basic-info banner stays visible.
    public static let basicInfoDisplaySeconds: TimeInterval = 5

    public struct BasicInfoBanner: Equatable, Sendable {
        public let photoID: String
        /// Omitted when the photo has no title.
        public let title: String?
        public let description: String?
        public let dateTakenText: String?
        public let placeName: String?
        /// Album title(s), omitted when unknown.
        public let albumNames: [String]
        /// Non-public visibility only (Friends, Family, Private, etc.).
        public let privacyLabel: String?

        public init(
            photoID: String,
            title: String?,
            description: String?,
            dateTakenText: String?,
            placeName: String?,
            albumNames: [String],
            privacyLabel: String?
        ) {
            self.photoID = photoID
            self.title = title
            self.description = description
            self.dateTakenText = dateTakenText
            self.placeName = placeName
            self.albumNames = albumNames
            self.privacyLabel = privacyLabel
        }
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var currentPhoto: FlickrPhoto?
    @Published public private(set) var currentImage: PlatformImage?
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var actionHint: String?
    @Published public private(set) var basicInfoBanner: BasicInfoBanner?
    @Published public private(set) var secondsRemaining: TimeInterval = 0
    @Published public private(set) var canAdvance: Bool = false
    @Published public private(set) var isInspecting: Bool = false

    private let metadata: PhotoMetadataStore
    private let imageCache: ImageCache
    private let syncService: PhotoSyncService?
    private let settingsStore: SettingsStore

    private var settings: AppSettings
    private var playlist: [FlickrPhoto] = []
    private var index: Int = 0
    /// Photo IDs successfully shown this session, oldest → newest. Left/previous walks this, not playlist index.
    private var displayHistory: [String] = []
    private static let maxDisplayHistory = 500
    private var dwellTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var basicInfoTask: Task<Void, Never>?
    private var geocodeTask: Task<Void, Never>?
    private var shownAt: Date?
    private var inspectingSince: Date?
    private var isRunning = false

    /// Auto-advance is blocked while info is open until dwell is done and info has been up for 300s.
    /// Always-show photo info skips this hold so slides advance on dwell alone.
    public var isImageChangeBlockedByInspection: Bool {
        guard isInspecting else { return false }
        if settingsStore.settings.alwaysShowPhotoInfo || settingsStore.settings.reviewMode { return false }
        let dwellDone = canAdvance || settings.testMode
        let inspectElapsed = inspectingSince.map { Date().timeIntervalSince($0) } ?? 0
        let holdDone = inspectElapsed >= Self.informationHoldSeconds
        return !(dwellDone && holdDone)
    }

    /// Seconds of info-hold still required before auto-advance can fire while info stays open.
    public var informationHoldSecondsRemaining: TimeInterval {
        guard isInspecting,
              !settingsStore.settings.alwaysShowPhotoInfo,
              !settingsStore.settings.reviewMode,
              let since = inspectingSince else { return 0 }
        return max(0, Self.informationHoldSeconds - Date().timeIntervalSince(since))
    }

    public init(
        metadata: PhotoMetadataStore,
        imageCache: ImageCache,
        syncService: PhotoSyncService?,
        settingsStore: SettingsStore
    ) {
        self.metadata = metadata
        self.imageCache = imageCache
        self.syncService = syncService
        self.settingsStore = settingsStore
        self.settings = settingsStore.settings
    }

    public func updateSettings(
        _ settings: AppSettings,
        resetPlaybackPosition: Bool = false
    ) async {
        let privacyChanged = settings.privacyLevel != self.settings.privacyLevel
            || settings.exactPrivacyMatch != self.settings.exactPrivacyMatch
        let notInAlbumTurnedOn = settings.effectiveNotInAlbumOnly && !self.settings.effectiveNotInAlbumOnly
        let sourceChanged = settings.source != self.settings.source
            || settings.effectiveNotInAlbumOnly != self.settings.effectiveNotInAlbumOnly
        self.settings = settings
        self.settings.normalizeDwell()
        if privacyChanged {
            try? await imageCache.purgeIneligible(
                privacyLevel: settings.privacyLevel,
                exactPrivacyMatch: settings.exactPrivacyMatch
            )
        }
        // New library / cache clear starts at the beginning; otherwise keep ordered resume.
        let restartAtBeginning = sourceChanged || resetPlaybackPosition
        if restartAtBeginning {
            clearOrderedResume()
        }
        if isRunning {
            let keepCurrent = !restartAtBeginning
            await rebuildPlaylist(
                keepCurrentIfPossible: keepCurrent,
                resumeOrderedPosition: keepCurrent
            )
            if restartAtBeginning {
                index = 0
            }
            await showCurrent(cacheOnly: keepCurrent)
            restartDwellTimer()
            if notInAlbumTurnedOn || settings.effectiveNotInAlbumOnly {
                scheduleAlbumContextBackfillIfNeeded()
            }
        }
    }

    /// Clears the ordered-playback bookmark so the next rebuild starts at index 0.
    public func clearOrderedResume() {
        if settingsStore.settings.orderedResumePhotoID != nil {
            var s = settingsStore.settings
            s.orderedResumePhotoID = nil
            settingsStore.settings = s
        }
        settings.orderedResumePhotoID = nil
    }

    public func start() async {
        isRunning = true
        state = .playing
        settings = settingsStore.settings
        displayHistory = []
        await rebuildPlaylist(keepCurrentIfPossible: false, resumeOrderedPosition: true)
        FlickrLog.info(
            "Slideshow start playlist=\(playlist.count) privacy=\(settings.privacyLevel.rawValue) order=\(settings.order.rawValue) index=\(index)"
        )
        // Prefer a cached frame; otherwise fetch one list page + one image (REST limiter bypassed once).
        await bootstrapFirstFrame()
        guard isRunning else { return }
        restartDwellTimer()
        startBackgroundSyncLoop()
        schedulePreloadAhead()
        scheduleAlbumContextBackfillIfNeeded()
    }

    /// Gets something on screen ASAP: one uncapped sync step if the playlist is empty, then one image download.
    private func bootstrapFirstFrame() async {
        if playlist.isEmpty, !settings.testMode, syncService != nil {
            statusMessage = "Fetching photo list…"
            do {
                _ = try await syncService?.syncOneStep(settings: settings, bypassRateLimit: true)
                await rebuildPlaylist(keepCurrentIfPossible: false, resumeOrderedPosition: true)
                FlickrLog.info("Bootstrap sync playlist=\(playlist.count)")
            } catch {
                FlickrLog.error("Bootstrap sync failed: \(error.localizedDescription)")
            }
        }

        guard !playlist.isEmpty else {
            state = .empty
            statusMessage = settings.testMode
                ? "Test mode: no eligible cached photos."
                : "No eligible photos yet. Syncing in the background…"
            return
        }

        await preferCachedPhotoAtStart()

        if await firstCachedIndex(from: index) != nil {
            await showCurrent(cacheOnly: true)
            return
        }

        if settings.testMode {
            await showCurrent(cacheOnly: true)
            return
        }

        // Download a single image for the start index before bulk ahead-preload.
        statusMessage = "Downloading first photo…"
        FlickrLog.info("Bootstrap: downloading first image at index=\(index)")
        await showCurrent(cacheOnly: false)
    }

    public func stop() {
        rememberOrderedPositionIfNeeded()
        isRunning = false
        dwellTask?.cancel()
        syncTask?.cancel()
        hintTask?.cancel()
        basicInfoTask?.cancel()
        geocodeTask?.cancel()
        dwellTask = nil
        syncTask = nil
        hintTask = nil
        basicInfoTask = nil
        geocodeTask = nil
        basicInfoBanner = nil
        state = .idle
        canAdvance = false
        secondsRemaining = 0
        isInspecting = false
        inspectingSince = nil
    }

    /// Call when the photo-info overlay opens or closes.
    /// Dwell keeps counting while open. Auto-advance needs dwell == 0 and 300s of info,
    /// or closing info after dwell has already reached 0.
    /// When always-show photo info is on, the overlay may stay open but the 300s hold never engages.
    public func setInspecting(_ inspecting: Bool) {
        settings = settingsStore.settings
        // Always-show / review mode keep full info visible without the manual "inspecting" hold.
        if settings.alwaysShowPhotoInfo || settings.reviewMode {
            if isInspecting || inspectingSince != nil {
                FlickrLog.info("Photo info always-show/review — inspect hold cleared")
            }
            isInspecting = false
            inspectingSince = nil
            return
        }
        if inspecting {
            if !isInspecting {
                inspectingSince = Date()
                FlickrLog.info(
                    "Photo info opened — dwell continues; auto-advance after dwell=0 and \(Int(Self.informationHoldSeconds))s info"
                )
            }
            isInspecting = true
        } else {
            isInspecting = false
            inspectingSince = nil
        }
    }

    /// ↑ — show this photo more often in random playback (up to 3 steps).
    public func bumpFrequencyUp() async {
        guard isRunning, let photo = currentPhoto else { return }
        let current = photo.resolvedPlaybackFrequency
        guard let next = current.increased() else {
            showActionHint("Already most often")
            return
        }
        await applyFrequency(next, photoID: photo.id)
        showActionHint(next.summary)
    }

    /// ↓ — show less often; from “less often”, hides the photo.
    public func bumpFrequencyDown() async {
        guard isRunning, let photo = currentPhoto else { return }
        let current = photo.resolvedPlaybackFrequency
        switch current.decreased() {
        case .hide:
            showActionHint("Hidden from slideshow")
            await hideCurrent()
        case .frequency(let next):
            await applyFrequency(next, photoID: photo.id)
            showActionHint(next.summary)
        }
    }

    private func applyFrequency(_ frequency: PlaybackFrequency, photoID: String) async {
        do {
            try await metadata.setPlaybackFrequency(photoID: photoID, frequency: frequency)
            if currentPhoto?.id == photoID {
                currentPhoto?.playbackFrequency = frequency
            }
            for i in playlist.indices where playlist[i].id == photoID {
                playlist[i].playbackFrequency = frequency
            }
            FlickrLog.info("Playback frequency for \(photoID) → \(frequency.title)")
        } catch {
            statusMessage = error.localizedDescription
            FlickrLog.error("Frequency update failed: \(error.localizedDescription)")
        }
    }

    private func showActionHint(_ message: String) {
        actionHint = message
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.actionHint == message {
                self.actionHint = nil
            }
        }
    }

    /// Advances only after minimum dwell (except test mode).
    public func advanceIfAllowed() async {
        guard isRunning else { return }
        guard canAdvance || settings.testMode else { return }
        await advance()
    }

    /// Goes to the previous photo only after minimum dwell (except test mode).
    public func retreatIfAllowed() async {
        guard isRunning else { return }
        guard canAdvance || settings.testMode else { return }
        await retreat()
    }

    /// Remote / key left-right: always change photo (ignores dwell and info hold).
    public func advanceFromRemote() async {
        guard isRunning else { return }
        await advance()
    }

    /// Remote / key left-right: always change photo (ignores dwell and info hold).
    public func retreatFromRemote() async {
        guard isRunning else { return }
        await retreat()
    }

    /// Hides the current photo from future playback (forgotten when the image cache is cleared).
    public func hideCurrent() async {
        guard isRunning, let photo = currentPhoto else { return }
        let followingID: String? = {
            guard !playlist.isEmpty else { return nil }
            for offset in 1..<playlist.count {
                let candidate = playlist[(index + offset) % playlist.count].id
                if candidate != photo.id { return candidate }
            }
            return nil
        }()
        do {
            try await metadata.hide(photoID: photo.id)
            try? await imageCache.purgePhotoFile(photoID: photo.id)
            FlickrLog.info("Hidden photo \(photo.id)")
            isInspecting = false
            inspectingSince = nil
            await rebuildPlaylist(keepCurrentIfPossible: false)
            if playlist.isEmpty {
                state = .empty
                currentPhoto = nil
                currentImage = nil
                statusMessage = "No more photos (hidden photos are forgotten when you clear the cache)."
                dwellTask?.cancel()
                return
            }
            if let followingID, let nextIndex = playlist.firstIndex(where: { $0.id == followingID }) {
                index = nextIndex
            } else {
                index = min(index, playlist.count - 1)
            }
            await showCurrent()
            restartDwellTimer()
        } catch {
            statusMessage = error.localizedDescription
            FlickrLog.error("Hide failed: \(error.localizedDescription)")
        }
    }

    /// Loads camera/EXIF when the metadata overlay opens (one photo — not used for playlist walks).
    /// Refresh album memberships for the current photo (used by the Mac/tvOS edit overlay).
    /// Uses cache when contexts are already known; pass `force` to re-check Flickr
    /// (always re-checks when a “Flicker Upload” claim is present).
    public func refreshAlbumMembershipsForCurrentPhoto(force: Bool = false) async {
        guard let photo = currentPhoto else { return }
        guard syncService != nil, !settings.testMode else { return }
        let hasUploadInboxClaim = photo.albumMemberships.contains(where: \.isUploadInbox)
            || (photo.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
        let updated = await resolveAlbumNames(
            for: photo,
            bypassRateLimit: true,
            force: force || hasUploadInboxClaim
        )
        applyUpdatedPhoto(updated)
    }

    /// Place + albums for the album-review panel; keeps the basic-info banner up until cleared.
    public func refreshBasicInfoForAlbumReview() async {
        guard let photo = currentPhoto else { return }
        let prepared = await prepareBasicInfo(for: photo)
        applyUpdatedPhoto(prepared)
        presentBasicInfoBanner(for: prepared, persistent: true)
    }

    /// Leaves album-review persistence; restores the normal timed banner if that setting is on.
    public func endAlbumReviewBasicInfo() {
        settings = settingsStore.settings
        basicInfoTask?.cancel()
        basicInfoTask = nil
        if settings.showBasicInformation, let photo = currentPhoto {
            presentBasicInfoBanner(for: photo, persistent: false)
        } else {
            basicInfoBanner = nil
        }
    }

    public func refreshDetailsForCurrentPhoto() async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else { return }
        let photoID = photo.id
        do {
            // Info + albums first so the overlay is useful; EXIF second (separate call).
            let enriched = try await syncService.enrichPhotoDetails(photoID: photoID, includeExif: false)
            if currentPhoto?.id == enriched.id {
                let withPlace = await resolvePlaceName(for: enriched)
                applyUpdatedPhoto(withPlace)
                if settings.effectiveNotInAlbumOnly, withPlace.isInAnyAlbum {
                    await rebuildPlaylist(keepCurrentIfPossible: false)
                    await showCurrent()
                    restartDwellTimer()
                    return
                }
                if settings.showBasicInformation, basicInfoBanner?.photoID == withPlace.id {
                    presentBasicInfoBanner(for: withPlace)
                }
            }
            let withExif = try await syncService.enrichPhotoDetails(photoID: photoID, includeExif: true)
            if currentPhoto?.id == withExif.id {
                applyUpdatedPhoto(withExif)
            }
        } catch {
            FlickrLog.error("Detail enrich failed for \(photoID): \(error.localizedDescription)")
        }
    }

    /// Change visibility on Flickr for the current photo (`write` OAuth required).
    public func setCurrentPhotoPrivacy(_ level: PrivacyLevel) async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        do {
            let updated = try await syncService.setPhotoPrivacy(photoID: photo.id, level: level)
            applyUpdatedPhoto(updated)
            if settings.showBasicInformation, basicInfoBanner?.photoID == updated.id {
                presentBasicInfoBanner(for: updated)
            }
            showActionHint("Privacy → \(level.title)")
            if settings.exactPrivacyMatch, !updated.matchesExactly(settings.privacyLevel) {
                // Album review stays on this photo; rebuild under the next advance.
                if isInspecting {
                    await rebuildPlaylist(keepCurrentIfPossible: true)
                } else {
                    await rebuildPlaylist(keepCurrentIfPossible: false)
                    await showCurrent()
                    restartDwellTimer()
                }
            }
        } catch {
            statusMessage = error.localizedDescription
            showActionHint("Privacy update failed")
            FlickrLog.error("setCurrentPhotoPrivacy failed: \(error.localizedDescription)")
        }
    }

    /// Soft-delete: move current photo to ``FlickrAlbum/toDeleteTitle`` (create if needed) and set private.
    public func markCurrentPhotoForDeletion() async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        do {
            let updated = try await syncService.markPhotoForDeletion(photoID: photo.id)
            applyUpdatedPhoto(updated)
            if settings.showBasicInformation, basicInfoBanner?.photoID == updated.id {
                presentBasicInfoBanner(for: updated)
            }
            showActionHint("Moved to \(FlickrAlbum.toDeleteTitle) · private")
            await rebuildPlaylist(keepCurrentIfPossible: false)
            await showCurrent()
            restartDwellTimer()
        } catch {
            statusMessage = error.localizedDescription
            showActionHint(Self.editFailureHint(for: error, action: "Delete"))
            FlickrLog.error("markCurrentPhotoForDeletion failed: \(error.localizedDescription)")
        }
    }

    /// Add the current photo to an album on Flickr (`write` OAuth required).
    public func addCurrentPhotoToAlbum(_ album: FlickrAlbum) async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        do {
            let moveFromCurrentAlbumID: String?
            if settings.removeFromExistingAlbumOnAssignment,
               case .album(let id, _) = settings.source,
               id != album.id,
               photo.belongsToAlbum(id: id) {
                moveFromCurrentAlbumID = id
            } else {
                moveFromCurrentAlbumID = nil
            }

            let assignment = try await syncService.addPhotoToAlbumDetailed(
                photoID: photo.id,
                album: album,
                alsoRemoveFromAlbumID: moveFromCurrentAlbumID
            )
            var updated = assignment.photo
            applyUpdatedPhoto(updated)

            var privacyNote: String?
            if let inferred = PrivacyLevel.inferredFromAlbumTitle(album.title),
               !updated.matchesExactly(inferred) {
                updated = try await syncService.setPhotoPrivacy(photoID: photo.id, level: inferred)
                applyUpdatedPhoto(updated)
                privacyNote = "privacy → \(inferred.title)"
                FlickrLog.info("Album \(album.title) set privacy to \(inferred.title) for \(photo.id)")
            }

            if settings.showBasicInformation, basicInfoBanner?.photoID == updated.id {
                presentBasicInfoBanner(for: updated)
            }
            var hint = "Added to \(album.title)"
            if !assignment.removedAlbumTitles.isEmpty {
                hint += " · removed from \(assignment.removedAlbumTitles.joined(separator: ", "))"
            }
            if let privacyNote {
                hint += " · \(privacyNote)"
            }
            showActionHint(hint)
            let privacyDroppedOut = settings.exactPrivacyMatch
                && !updated.matchesExactly(settings.privacyLevel)
            let leftSourceAlbum = hasLeftAlbumSource(updated)
            if settings.effectiveNotInAlbumOnly || privacyDroppedOut || leftSourceAlbum {
                await rebuildPlaylistAfterCurrentDropped(stillInspecting: isInspecting)
            }
        } catch {
            statusMessage = error.localizedDescription
            showActionHint(Self.editFailureHint(for: error, action: "Add to album"))
            FlickrLog.error("addCurrentPhotoToAlbum failed: \(error.localizedDescription)")
        }
    }

    /// Remove the current photo from an album on Flickr (`write` OAuth required).
    public func removeCurrentPhotoFromAlbum(albumID: String, title: String?) async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        do {
            let updated = try await syncService.removePhotoFromAlbum(photoID: photo.id, albumID: albumID)
            applyUpdatedPhoto(updated)
            if settings.showBasicInformation, basicInfoBanner?.photoID == updated.id {
                presentBasicInfoBanner(for: updated)
            }
            showActionHint("Removed from \(title ?? "album")")
            if settings.effectiveNotInAlbumOnly || hasLeftAlbumSource(updated) {
                await rebuildPlaylistAfterCurrentDropped(stillInspecting: isInspecting)
            }
        } catch {
            statusMessage = error.localizedDescription
            showActionHint(Self.editFailureHint(for: error, action: "Remove from album"))
            FlickrLog.error("removeCurrentPhotoFromAlbum failed: \(error.localizedDescription)")
        }
    }

    /// Current photo left the playlist (filed out of the Library album). Keep showing it while
    /// reviewing, but point `index` at the next remaining photo so Done advances forward —
    /// not back to the start of the album.
    private func rebuildPlaylistAfterCurrentDropped(stillInspecting: Bool) async {
        let dropIndex = index
        await rebuildPlaylist(
            keepCurrentIfPossible: false,
            indexIfCurrentDropped: dropIndex
        )
        if stillInspecting {
            return
        }
        await showCurrent()
        restartDwellTimer()
    }

    private func hasLeftAlbumSource(_ photo: FlickrPhoto) -> Bool {
        if case .album(let id, _) = settings.source {
            return !photo.belongsToAlbum(id: id)
        }
        return false
    }

    private static func editFailureHint(for error: Error, action: String) -> String {
        if case FlickrError.api(let code, _) = error, code == 99 {
            return "\(action) needs write access — sign out and sign in again"
        }
        return "\(action) failed: \(error.localizedDescription)"
    }

    /// Add tags to the current photo on Flickr (`write` OAuth required).
    public func addTagsToCurrentPhoto(_ tags: [String]) async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        let cleaned = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        do {
            let updated = try await syncService.addTags(photoID: photo.id, tags: cleaned)
            applyUpdatedPhoto(updated)
            showActionHint(cleaned.count == 1 ? "Tagged \(cleaned[0])" : "Added \(cleaned.count) tags")
        } catch {
            statusMessage = error.localizedDescription
            showActionHint("Add tag failed")
            FlickrLog.error("addTagsToCurrentPhoto failed: \(error.localizedDescription)")
        }
    }

    /// Remove a tag from the current photo on Flickr (`write` OAuth required).
    public func removeTagFromCurrentPhoto(_ tag: PhotoTag) async {
        guard let photo = currentPhoto else { return }
        guard let syncService, !settings.testMode else {
            statusMessage = settings.testMode ? "Turn off test mode to edit on Flickr." : "Sign in to edit."
            return
        }
        do {
            let updated = try await syncService.removeTag(photoID: photo.id, tagID: tag.id)
            applyUpdatedPhoto(updated)
            showActionHint("Removed tag \(tag.raw)")
        } catch {
            statusMessage = error.localizedDescription
            showActionHint("Remove tag failed")
            FlickrLog.error("removeTagFromCurrentPhoto failed: \(error.localizedDescription)")
        }
    }

    private func applyUpdatedPhoto(_ photo: FlickrPhoto) {
        currentPhoto = photo
        for i in playlist.indices where playlist[i].id == photo.id {
            playlist[i] = photo
        }
    }

    private func advance() async {
        guard !playlist.isEmpty else { return }
        // Filed out of the Library album during review: index already targets the next member.
        if let currentID = currentPhoto?.id,
           playlist.firstIndex(where: { $0.id == currentID }) == nil {
            FlickrLog.info("Advance from detached review photo → playlist index \(index)")
            await showCurrent()
            restartDwellTimer()
            await preloadAhead()
            return
        }
        index = (index + 1) % playlist.count
        if index == 0 && settings.effectivePlaybackOrder == .random {
            await rebuildPlaylist(keepCurrentIfPossible: false, resumeOrderedPosition: false)
        }
        await showCurrent()
        restartDwellTimer()
        await preloadAhead()
    }

    private func retreat() async {
        guard !playlist.isEmpty else { return }

        // Prefer the order photos were actually shown (skips, cache jumps, random reshuffles
        // make playlist index-1 differ from "what I just saw").
        while displayHistory.count >= 2 {
            displayHistory.removeLast()
            let previousID = displayHistory[displayHistory.count - 1]
            if let previousIndex = playlist.firstIndex(where: { $0.id == previousID }) {
                index = previousIndex
                FlickrLog.info("Retreat via display history → \(previousID) (history=\(displayHistory.count))")
                await showCurrent()
                restartDwellTimer()
                await preloadAhead()
                return
            }
            // Photo left the playlist (hidden/filtered); keep peeling history.
        }

        index = (index - 1 + playlist.count) % playlist.count
        FlickrLog.info("Retreat via playlist index → \(index)")
        await showCurrent()
        restartDwellTimer()
        await preloadAhead()
    }

    private func recordDisplay(_ photoID: String) {
        if displayHistory.last == photoID { return }
        displayHistory.append(photoID)
        if displayHistory.count > Self.maxDisplayHistory {
            displayHistory.removeFirst(displayHistory.count - Self.maxDisplayHistory)
        }
    }

    /// Place + album lookups required before the image and basic-info banner are shown together.
    private func prepareBasicInfo(for photo: FlickrPhoto) async -> FlickrPhoto {
        var prepared = await resolvePlaceName(for: photo)
        // Single current-slide lookup may bypass; never used for bulk backfill.
        prepared = await resolveAlbumNames(for: prepared, bypassRateLimit: true)
        return prepared
    }

    private func presentBasicInfoBanner(for photo: FlickrPhoto, persistent: Bool = false) {
        // Album review always shows basic info; otherwise respect the setting.
        guard persistent || settings.showBasicInformation else {
            basicInfoBanner = nil
            basicInfoTask?.cancel()
            return
        }
        let formatter = FlickrPhoto.defaultMetadataDateFormatter
        basicInfoBanner = BasicInfoBanner(
            photoID: photo.id,
            title: photo.displayTitle,
            description: photo.trimmedDescription,
            dateTakenText: photo.dateTaken.map { formatter.string(from: $0) },
            placeName: photo.placeName,
            albumNames: photo.albumDisplayNames,
            privacyLabel: photo.isPublic ? nil : photo.privacyLabel
        )
        basicInfoTask?.cancel()
        guard !persistent else { return }
        let photoID = photo.id
        basicInfoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.basicInfoDisplaySeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.basicInfoBanner?.photoID == photoID {
                self.basicInfoBanner = nil
            }
        }
    }

    /// Reverse-geocode when coordinates exist and the cached place name is missing/stale.
    @discardableResult
    private func resolvePlaceName(for photo: FlickrPhoto) async -> FlickrPhoto {
        guard photo.hasGeoCoordinates,
              let latitude = photo.latitude,
              let longitude = photo.longitude else {
            return photo
        }
        let key = LocationFormat.coordinateKey(latitude: latitude, longitude: longitude)
        if let existing = photo.placeName,
           !existing.isEmpty,
           photo.placeNameCoordinateKey == key {
            return photo
        }
        guard let name = await PlaceGeocoder.placeName(
            latitude: latitude,
            longitude: longitude,
            geoAccuracy: photo.geoAccuracy
        ) else {
            return photo
        }
        guard !Task.isCancelled else { return photo }

        var updated = photo
        updated.placeName = name
        updated.placeNameCoordinateKey = key
        if currentPhoto?.id == photo.id {
            currentPhoto = updated
        }
        for i in playlist.indices where playlist[i].id == photo.id {
            playlist[i].placeName = name
            playlist[i].placeNameCoordinateKey = key
        }
        try? await metadata.replacePhoto(updated)
        FlickrLog.info("Geocoded \(photo.id) → \(name)")
        return updated
    }

    /// Fetches album memberships once when missing; results are persisted on the photo.
    /// Uses contexts-only API — never pulls EXIF. Defaults to the shared 1 call/minute limiter.
    private func resolveAlbumNames(
        for photo: FlickrPhoto,
        bypassRateLimit: Bool = false,
        force: Bool = false
    ) async -> FlickrPhoto {
        let hasUploadInboxClaim = photo.albumMemberships.contains(where: \.isUploadInbox)
            || (photo.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
        if !force, photo.albumContextsFetched, !hasUploadInboxClaim { return photo }
        guard let syncService, !settings.testMode else { return photo }
        do {
            let enriched = try await syncService.enrichAlbumContexts(
                photoID: photo.id,
                bypassRateLimit: bypassRateLimit,
                force: force || hasUploadInboxClaim
            )
            if currentPhoto?.id == photo.id {
                currentPhoto = enriched
            }
            for i in playlist.indices where playlist[i].id == photo.id {
                playlist[i].albumMemberships = enriched.albumMemberships
                playlist[i].albumTitle = enriched.albumTitle
                playlist[i].albumId = enriched.albumId
                playlist[i].albumIndex = enriched.albumIndex
                playlist[i].albumContextsFetched = enriched.albumContextsFetched
            }
            return enriched
        } catch {
            FlickrLog.error("Album lookup failed for \(photo.id): \(error.localizedDescription)")
            return photo
        }
    }

    private func schedulePlaceNameResolution(for photo: FlickrPhoto) {
        geocodeTask?.cancel()
        geocodeTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.resolvePlaceName(for: photo)
        }
    }

    /// After a cache-only first frame, finish basic-info fields without blocking the image.
    private func scheduleBasicInfoEnrichment(for photo: FlickrPhoto) {
        let photoID = photo.id
        Task { [weak self] in
            guard let self else { return }
            var prepared = await self.resolvePlaceName(for: photo)
            prepared = await self.resolveAlbumNames(for: prepared)
            guard self.isRunning, self.currentPhoto?.id == photoID else { return }
            self.applyUpdatedPhoto(prepared)
            if self.settings.effectiveNotInAlbumOnly, prepared.isInAnyAlbum {
                await self.rebuildPlaylist(keepCurrentIfPossible: false)
                await self.showCurrent(cacheOnly: true)
                self.restartDwellTimer()
                return
            }
            if self.settings.showBasicInformation {
                self.presentBasicInfoBanner(for: prepared)
            }
        }
    }

    /// After cache-only show, confirm the photo is truly album-free; advance if not.
    private func scheduleNotInAlbumVerification(for photo: FlickrPhoto) {
        let photoID = photo.id
        Task { [weak self] in
            guard let self else { return }
            let resolved = await self.resolveAlbumNames(for: photo)
            guard self.isRunning, self.currentPhoto?.id == photoID else { return }
            self.applyUpdatedPhoto(resolved)
            if resolved.isInAnyAlbum {
                FlickrLog.info("Advancing — \(photoID) is in an album")
                await self.rebuildPlaylist(keepCurrentIfPossible: false)
                await self.showCurrent(cacheOnly: true)
                self.restartDwellTimer()
            }
        }
    }

    /// Warm album memberships for the next few playlist photos so Y / Done stay snappy.
    public func prefetchAlbumMembershipsAhead(count: Int = 3) async {
        guard syncService != nil, !settings.testMode else { return }
        let start = index
        for offset in 0..<max(0, count) {
            // Re-check each iteration — playlist can clear while awaiting Flickr.
            let playlistCount = playlist.count
            guard playlistCount > 0 else { return }
            let i = (start + offset) % playlistCount
            guard playlist.indices.contains(i) else { return }
            let photo = playlist[i]
            if photo.albumContextsFetched {
                let hasUploadInboxClaim = photo.albumMemberships.contains(where: \.isUploadInbox)
                    || (photo.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
                if !hasUploadInboxClaim { continue }
            }
            // First (current) may bypass; the rest share the 1/min limiter.
            _ = await resolveAlbumNames(
                for: photo,
                bypassRateLimit: offset == 0,
                force: false
            )
            if Task.isCancelled { return }
        }
    }

    private func scheduleAlbumReviewPrefetch() {
        Task { [weak self] in
            await self?.prefetchAlbumMembershipsAhead(count: 3)
        }
    }

    /// Album playlists are merge-built from cache; re-check Flickr when membership may be stale
    /// (especially “Flicker Upload” after Upload-Tidy / filing elsewhere).
    private func scheduleAlbumSourceMembershipVerification(for photo: FlickrPhoto, albumId: String) {
        let photoID = photo.id
        Task { [weak self] in
            guard let self else { return }
            let force = photo.albumMemberships.contains(where: \.isUploadInbox)
                || (photo.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
                || {
                    if case .album(_, let title) = self.settings.source {
                        return FlickrAlbum.titlesMatchUploadInbox(title)
                    }
                    return false
                }()
            let resolved = await self.resolveAlbumNames(for: photo, force: force)
            guard self.isRunning, self.currentPhoto?.id == photoID else { return }
            self.applyUpdatedPhoto(resolved)
            if !resolved.belongsToAlbum(id: albumId) {
                FlickrLog.info("Advancing — \(photoID) no longer in album \(albumId)")
                await self.rebuildPlaylist(keepCurrentIfPossible: false)
                await self.showCurrent(cacheOnly: true)
                self.restartDwellTimer()
            }
        }
    }

    /// Resolve album membership ahead of time for “not in album”.
    /// Uses the shared 1 call/minute limiter — never bursts.
    private func scheduleAlbumContextBackfillIfNeeded() {
        guard settings.effectiveNotInAlbumOnly, !settings.testMode, syncService != nil else { return }
        Task { [weak self] in
            guard let self, let syncService = self.syncService else { return }
            // Prefer locally cached images first so the slideshow can keep playing.
            var candidates = await self.metadata.allPhotos()
                .filter { $0.inPhotostream && !$0.albumContextsFetched && !$0.isInAnyAlbum }
            candidates.sort { lhs, rhs in
                let l = lhs.localFileName != nil
                let r = rhs.localFileName != nil
                if l != r { return l && !r }
                return false
            }
            for photo in candidates.prefix(100) {
                if Task.isCancelled || !self.isRunning { return }
                if !self.settingsStore.settings.effectiveNotInAlbumOnly { return }
                do {
                    let updated = try await syncService.enrichAlbumContexts(
                        photoID: photo.id,
                        bypassRateLimit: false
                    )
                    await self.rebuildPlaylist(keepCurrentIfPossible: true)
                    if updated.isInAnyAlbum,
                       self.currentPhoto?.id == updated.id {
                        await self.showCurrent(cacheOnly: true)
                        self.restartDwellTimer()
                    } else if self.currentImage == nil, !self.playlist.isEmpty {
                        await self.preferCachedPhotoAtStart()
                        await self.showCurrent(cacheOnly: true)
                        self.restartDwellTimer()
                    }
                } catch {
                    FlickrLog.error("Album backfill failed for \(photo.id): \(error.localizedDescription)")
                }
            }
        }
    }

    private func rebuildPlaylist(
        keepCurrentIfPossible: Bool,
        resumeOrderedPosition: Bool = false,
        indexIfCurrentDropped: Int? = nil
    ) async {
        let currentID = currentPhoto?.id
        let eligible = await metadata.eligiblePhotos(
            level: settings.privacyLevel,
            source: settings.source,
            exactPrivacyMatch: settings.exactPrivacyMatch,
            notInAlbumOnly: settings.effectiveNotInAlbumOnly
        )
        // Skip photos with no ~1080-class size — Flickr simply didn't publish h/k/b/c for them.
        var displayable = eligible.filter { ImageSizePicker.hasPreferredSize($0) }
        if settings.effectiveNotInAlbumOnly {
            // Confirmed album-free first, then unknowns (verified when shown / by backfill).
            let confirmed = displayable.filter { $0.albumContextsFetched }
            let unknown = displayable.filter { !$0.albumContextsFetched }
            displayable = confirmed + unknown
            FlickrLog.info(
                "Not-in-album playlist candidates confirmed=\(confirmed.count) unknown=\(unknown.count)"
            )
        }
        let skipped = eligible.count - displayable.count
        if skipped > 0 {
            FlickrLog.info("Playlist skipped \(skipped) photo(s) with no 1080-equivalent size")
        }
        let order = settings.effectivePlaybackOrder
        let albumID: String?
        let albumPhotoOrder: [String]?
        if case .album(let id, _) = settings.source {
            albumID = id
            albumPhotoOrder = order == .albumOrder
                ? await metadata.albumPhotoOrder(albumId: id)
                : nil
        } else {
            albumID = nil
            albumPhotoOrder = nil
        }
        // When mixing confirmed+unknown, preserve that priority instead of re-shuffling unknowns first.
        if settings.effectiveNotInAlbumOnly, order != .random {
            let confirmed = displayable.filter(\.albumContextsFetched)
            let unknown = displayable.filter { !$0.albumContextsFetched }
            playlist = PlaylistBuilder.build(
                photos: confirmed,
                order: order,
                albumID: albumID,
                albumPhotoOrder: albumPhotoOrder
            ) + PlaylistBuilder.build(
                photos: unknown,
                order: order,
                albumID: albumID,
                albumPhotoOrder: albumPhotoOrder
            )
        } else {
            playlist = PlaylistBuilder.build(
                photos: displayable,
                order: order,
                albumID: albumID,
                albumPhotoOrder: albumPhotoOrder
            )
        }
        if keepCurrentIfPossible, let currentID, let newIndex = playlist.firstIndex(where: { $0.id == currentID }) {
            index = newIndex
        } else if let dropped = indexIfCurrentDropped, !playlist.isEmpty {
            // Photo left the Library album: keep album position so Done moves forward.
            index = min(max(0, dropped), playlist.count - 1)
            FlickrLog.info(
                "Playlist rebuilt after drop id=\(currentID ?? "?") → index \(index)/\(playlist.count)"
            )
        } else if resumeOrderedPosition,
                  order != .random,
                  let resumeID = settingsStore.settings.orderedResumePhotoID
                    ?? settings.orderedResumePhotoID,
                  let newIndex = playlist.firstIndex(where: { $0.id == resumeID }) {
            index = newIndex
            FlickrLog.info("Resuming ordered playback at photo \(resumeID) index=\(newIndex)")
        } else {
            index = 0
        }
        if playlist.isEmpty {
            state = .empty
            currentPhoto = nil
            currentImage = nil
            if settings.effectiveNotInAlbumOnly {
                statusMessage = "Looking for photos not in any album…"
                scheduleAlbumContextBackfillIfNeeded()
            } else {
                statusMessage = settings.testMode
                    ? "Test mode: no eligible cached photos with a displayable size."
                    : "No photos with a 1080-equivalent size yet."
            }
        } else if isRunning {
            state = .playing
        }
    }

    private func showCurrent() async {
        await showCurrent(skipping: [], cacheOnly: false)
    }

    private func showCurrent(cacheOnly: Bool) async {
        await showCurrent(skipping: [], cacheOnly: cacheOnly)
    }

    private func showCurrent(skipping skippedIDs: Set<String>, cacheOnly: Bool) async {
        settings = settingsStore.settings
        guard playlist.indices.contains(index) else {
            currentPhoto = nil
            currentImage = nil
            return
        }
        let photo = playlist[index]
        if skippedIDs.contains(photo.id) {
            // Every remaining playlist entry failed — stop looping.
            currentPhoto = nil
            currentImage = nil
            statusMessage = "No displayable photos in the current playlist."
            state = .empty
            return
        }
        if !ImageSizePicker.hasPreferredSize(photo) {
            FlickrLog.info("Skipping photo \(photo.id) — no 1080-equivalent size")
            await skipUnshowable(from: index, skipped: skippedIDs.union([photo.id]), cacheOnly: cacheOnly)
            return
        }
        // Do not publish the new image until basic-info fields are ready (when that option is on).
        // Keep the previous frame + banner visible until the swap below.
        var photoToShow = photo
        shownAt = Date()
        canAdvance = settings.testMode
        rememberOrderedPositionIfNeeded()
        let allowNetwork = !cacheOnly && !settings.testMode
        let wantBasicInfo = settings.showBasicInformation
        do {
            if settings.effectiveNotInAlbumOnly, photoToShow.isInAnyAlbum {
                FlickrLog.info("Skipping photo \(photoToShow.id) — in an album (not-in-album filter)")
                await rebuildPlaylist(keepCurrentIfPossible: false)
                await showCurrent(skipping: skippedIDs.union([photoToShow.id]), cacheOnly: cacheOnly)
                return
            }

            // First paint must not wait on rate-limited album probes — show, then verify in background.
            // Capture an immutable copy so mutation of `photoToShow` below is Swift 6–safe.
            let photoForImageLoad = photoToShow
            async let imageTask = imageCache.loadImage(
                for: photoForImageLoad,
                privacyLevel: settings.privacyLevel,
                allowNetwork: allowNetwork,
                exactPrivacyMatch: settings.exactPrivacyMatch
            )
            if wantBasicInfo, !cacheOnly {
                photoToShow = await prepareBasicInfo(for: photoToShow)
                if settings.effectiveNotInAlbumOnly, photoToShow.isInAnyAlbum {
                    FlickrLog.info("Skipping photo \(photoToShow.id) — in an album after basic-info lookup")
                    await rebuildPlaylist(keepCurrentIfPossible: false)
                    await showCurrent(skipping: skippedIDs.union([photoToShow.id]), cacheOnly: cacheOnly)
                    return
                }
            }
            let image = try await imageTask

            // Banner before image so the first paint of the new slide includes basic info.
            if wantBasicInfo {
                presentBasicInfoBanner(for: photoToShow)
                if cacheOnly {
                    // Fill place/album after the frame is up (no EXIF; rate-limited).
                    scheduleBasicInfoEnrichment(for: photoToShow)
                }
            } else {
                basicInfoBanner = nil
                schedulePlaceNameResolution(for: photoToShow)
            }
            if settings.effectiveNotInAlbumOnly, !photoToShow.albumContextsFetched {
                scheduleNotInAlbumVerification(for: photoToShow)
            }
            if case .album(let albumId, let title) = settings.source {
                let uploadSource = FlickrAlbum.titlesMatchUploadInbox(title)
                let uploadClaim = photoToShow.albumMemberships.contains(where: \.isUploadInbox)
                    || (photoToShow.albumTitle.map(FlickrAlbum.titlesMatchUploadInbox) ?? false)
                if uploadSource || uploadClaim || !photoToShow.albumContextsFetched {
                    scheduleAlbumSourceMembershipVerification(for: photoToShow, albumId: albumId)
                }
            }
            currentPhoto = photoToShow
            currentImage = image
            statusMessage = nil
            state = .playing
            recordDisplay(photoToShow.id)
            // Fresh 300s info-hold clock when info stays open across slides (manual inspect only).
            if isInspecting, !settingsStore.settings.alwaysShowPhotoInfo {
                inspectingSince = Date()
            }
            if isInspecting {
                scheduleAlbumReviewPrefetch()
            }
            FlickrLog.info(
                "Showing photo \(photoToShow.id) (\(index + 1)/\(playlist.count)) history=\(displayHistory.count) cacheOnly=\(cacheOnly)"
            )
        } catch FlickrError.missingSizeURL {
            FlickrLog.info("Skipping photo \(photo.id) — missing size URL at load time")
            await skipUnshowable(from: index, skipped: skippedIDs.union([photo.id]), cacheOnly: cacheOnly)
            return
        } catch FlickrError.cacheFullProtected {
            currentImage = nil
            statusMessage = nil
            FlickrLog.info("Cache full under retention; skipping uncached photo \(photo.id)")
            if let nextCached = await firstCachedIndex(from: index + 1) {
                index = nextCached
                await showCurrent(skipping: skippedIDs, cacheOnly: cacheOnly)
                return
            }
        } catch FlickrError.testModeBlocksNetwork {
            await handleMissingLocalImage(
                for: photo,
                skippedIDs: skippedIDs,
                cacheOnly: cacheOnly
            )
            return
        } catch {
            if cacheOnly {
                await handleMissingLocalImage(
                    for: photo,
                    skippedIDs: skippedIDs,
                    cacheOnly: true
                )
                return
            }
            // Don't surface per-photo errors as an info panel — skip forward.
            FlickrLog.error("Skipping photo \(photo.id): \(error.localizedDescription)")
            await skipUnshowable(from: index, skipped: skippedIDs.union([photo.id]), cacheOnly: false)
            return
        }
        schedulePreloadAhead()
    }

    private func handleMissingLocalImage(
        for photo: FlickrPhoto,
        skippedIDs: Set<String>,
        cacheOnly: Bool
    ) async {
        FlickrLog.info("Photo \(photo.id) not on disk (cacheOnly=\(cacheOnly))")
        if let nextCached = await firstCachedIndex(from: index + 1),
           !skippedIDs.contains(playlist[nextCached].id) {
            index = nextCached
            await showCurrent(skipping: skippedIDs.union([photo.id]), cacheOnly: true)
            return
        }
        currentImage = nil
        statusMessage = settings.testMode
            ? "Test mode: no eligible cached photos."
            : "Waiting for photos to cache…"
        schedulePreloadAhead()
    }

    private func skipUnshowable(from start: Int, skipped: Set<String>, cacheOnly: Bool = false) async {
        guard !playlist.isEmpty else {
            state = .empty
            currentPhoto = nil
            currentImage = nil
            return
        }
        if cacheOnly {
            if let nextCached = await firstCachedIndex(from: start + 1),
               !skipped.contains(playlist[nextCached].id) {
                index = nextCached
                await showCurrent(skipping: skipped, cacheOnly: true)
            } else {
                currentImage = nil
                statusMessage = "Waiting for photos to cache…"
                schedulePreloadAhead()
            }
            return
        }
        index = (start + 1) % playlist.count
        await showCurrent(skipping: skipped, cacheOnly: false)
    }

    /// On launch, jump to a locally cached image so the screen fills immediately.
    /// Keeps the resume index when that photo is already on disk; otherwise walks forward.
    private func preferCachedPhotoAtStart() async {
        guard !playlist.isEmpty else { return }
        let resumeIndex = index
        guard let cached = await firstCachedIndex(from: resumeIndex) else {
            FlickrLog.info("No cached images available at start — waiting for cache before first photo")
            return
        }
        if cached != resumeIndex {
            FlickrLog.info(
                "Starting from cached photo index=\(cached) (resume index=\(resumeIndex) not on disk)"
            )
            index = cached
        } else {
            FlickrLog.info("Starting from cached resume photo index=\(cached)")
        }
    }

    private func firstCachedIndex(from start: Int) async -> Int? {
        guard !playlist.isEmpty else { return nil }
        let count = playlist.count
        let origin = ((start % count) + count) % count
        for offset in 0..<count {
            let i = (origin + offset) % count
            if await imageCache.localURL(for: playlist[i]) != nil {
                return i
            }
        }
        return nil
    }

    private func rememberOrderedPositionIfNeeded() {
        guard settings.effectivePlaybackOrder != .random, let id = currentPhoto?.id else { return }
        if settingsStore.settings.orderedResumePhotoID == id,
           settings.orderedResumePhotoID == id {
            return
        }
        var s = settingsStore.settings
        s.orderedResumePhotoID = id
        settingsStore.settings = s
        settings.orderedResumePhotoID = id
    }

    /// Kick off ahead-of-time downloads without blocking the current slide.
    private func schedulePreloadAhead() {
        Task { [weak self] in
            await self?.preloadAhead()
        }
    }

    private func preloadAhead() async {
        guard !playlist.isEmpty, isRunning else { return }

        // If nothing is on screen yet, download the current slide first (don't wait on N ahead images).
        if currentImage == nil, !settings.testMode {
            let current = playlist[index]
            if ImageSizePicker.hasPreferredSize(current) {
                do {
                    _ = try await imageCache.ensureLocalImage(
                        for: current,
                        privacyLevel: settings.privacyLevel,
                        allowNetwork: true,
                        exactPrivacyMatch: settings.exactPrivacyMatch
                    )
                    if isRunning, currentImage == nil {
                        await showCurrent(cacheOnly: true)
                        restartDwellTimer()
                    }
                } catch {
                    FlickrLog.error("Priority first-image download failed: \(error.localizedDescription)")
                }
            }
        }

        var upcoming: [FlickrPhoto] = []
        let playlistCount = playlist.count
        guard playlistCount > 0 else { return }
        for offset in 1...settings.preloadCount {
            let i = (index + offset) % playlistCount
            upcoming.append(playlist[i])
        }
        await imageCache.preload(
            photos: upcoming,
            privacyLevel: settings.privacyLevel,
            allowNetwork: !settings.testMode,
            count: settings.preloadCount,
            exactPrivacyMatch: settings.exactPrivacyMatch
        )
        // Cold start fallback: show the first local photo if we still have nothing on screen.
        if isRunning, currentImage == nil, let cached = await firstCachedIndex(from: index) {
            index = cached
            await showCurrent(cacheOnly: true)
            restartDwellTimer()
        }
    }

    private func restartDwellTimer() {
        dwellTask?.cancel()
        settings = settingsStore.settings
        shownAt = Date()

        // Review mode: info stays open; no auto-advance — only manual ← → / Space.
        if settings.reviewMode {
            secondsRemaining = 0
            canAdvance = true
            FlickrLog.info("Review mode — auto-advance disabled")
            return
        }

        let dwell = settings.effectiveDwellSeconds
        secondsRemaining = dwell
        canAdvance = settings.testMode

        dwellTask = Task { [weak self] in
            guard let self else { return }
            let step: TimeInterval = 0.25
            var left = dwell
            // Phase 1: dwell always counts down, including while info is open.
            while left > 0 {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                if Task.isCancelled { return }
                left -= step
                await MainActor.run {
                    if self.settingsStore.settings.reviewMode {
                        self.secondsRemaining = 0
                        self.canAdvance = true
                        return
                    }
                    let elapsed = Date().timeIntervalSince(self.shownAt ?? Date())
                    let minDwell = self.settings.testMode
                        ? AppSettings.testModeMinimumDwellSeconds
                        : AppSettings.minimumDwellSeconds
                    let newCanAdvance = elapsed >= minDwell || self.settings.testMode
                    // Album-review UI observes the engine — skip dwell ticks while inspecting
                    // so pickers/menus don't flash on every timer publish.
                    if !self.isInspecting {
                        self.secondsRemaining = max(0, left)
                    }
                    if self.canAdvance != newCanAdvance {
                        self.canAdvance = newCanAdvance
                    }
                }
                if await MainActor.run(body: { self.settingsStore.settings.reviewMode }) {
                    return
                }
            }
            await MainActor.run {
                self.secondsRemaining = 0
                self.canAdvance = true
            }
            if Task.isCancelled { return }
            if await MainActor.run(body: { self.settingsStore.settings.reviewMode }) {
                return
            }

            // Phase 2: if info is open (and not always-show/review), wait for the 300s inspect hold.
            // Always-show skips this so slides advance when dwell hits 0.
            // Closing info while dwell is already 0 exits this loop and advances.
            while await MainActor.run(body: {
                self.settings = self.settingsStore.settings
                if self.settings.reviewMode { return false }
                return self.isInspecting && !self.settings.alwaysShowPhotoInfo
            }) {
                if Task.isCancelled { return }
                let holdRemaining = await MainActor.run(body: { self.informationHoldSecondsRemaining })
                if holdRemaining <= 0 { break }
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            }
            if Task.isCancelled { return }
            if await MainActor.run(body: { self.settingsStore.settings.reviewMode }) {
                return
            }
            await self.advance()
        }
    }

    private func startBackgroundSyncLoop() {
        syncTask?.cancel()
        guard let syncService, !settings.testMode else { return }
        syncTask = Task { [weak self] in
            while let self, self.isRunning {
                if Task.isCancelled { return }
                if self.settings.testMode { return }
                do {
                    let result = try await syncService.syncOneStep(settings: self.settings)
                    await self.handleSyncResult(result)
                } catch is CancellationError {
                    return
                } catch {
                    FlickrLog.error("Sync step failed: \(error.localizedDescription)")
                    await MainActor.run {
                        self.statusMessage = error.localizedDescription
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func handleSyncResult(_ result: PhotoSyncService.SyncResult) async {
        switch result {
        case .fetchedPhotos, .fetchedAlbums, .complete:
            let wasEmpty = playlist.isEmpty
            await rebuildPlaylist(keepCurrentIfPossible: true)
            if wasEmpty, !playlist.isEmpty, currentImage == nil {
                await preferCachedPhotoAtStart()
                if await firstCachedIndex(from: index) != nil || settings.testMode {
                    await showCurrent(cacheOnly: true)
                } else {
                    statusMessage = "Downloading first photo…"
                    await showCurrent(cacheOnly: false)
                }
                restartDwellTimer()
                schedulePreloadAhead()
            }
        }
    }
}
