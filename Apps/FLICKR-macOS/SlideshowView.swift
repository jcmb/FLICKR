import SwiftUI
import FlickrKit
import AppKit

struct SlideshowView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @Binding var isPresented: Bool
    @State private var engine: SlideshowEngine?

    var body: some View {
        Group {
            if let engine {
                SlideshowCanvas(engine: engine, onClose: close)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView()
                }
            }
        }
        .task {
            enterFullscreen()
            let created = session.makeSlideshow()
            engine = created
            await created.start()
        }
        .onDisappear {
            engine?.stop()
            exitFullscreen()
        }
    }

    private func close() {
        engine?.stop()
        exitFullscreen()
        isPresented = false
    }

    private func enterFullscreen() {
        NSApp.windows.first?.toggleFullScreen(nil)
    }

    private func exitFullscreen() {
        if let window = NSApp.windows.first, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }
}

private struct SlideshowCanvas: View {
    @ObservedObject var engine: SlideshowEngine
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    var onClose: () -> Void
    @State private var showMetadata = false
    @StateObject private var debugLog = MacInteractionDebugLog()

    private var alwaysShowInfo: Bool {
        settingsStore.settings.alwaysShowPhotoInfo || settingsStore.settings.reviewMode
    }
    private var infoVisible: Bool { alwaysShowInfo || showMetadata }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { toggleMetadataFromBackground() }

            if let image = engine.currentImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(engine.currentPhoto?.id)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleMetadataFromBackground() }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(engine.statusMessage ?? "Loading…")
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }

            if infoVisible, let photo = engine.currentPhoto {
                PhotoMetadataOverlay(photo: photo, engine: engine, onRequestWriteReauth: {
                    Task {
                        await session.signOut()
                        onClose()
                    }
                })
                    .transition(.opacity)
            }

            if let banner = engine.basicInfoBanner {
                BasicInfoBannerView(banner: banner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if let hint = engine.actionHint {
                Text(hint)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.75))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, engine.basicInfoBanner == nil ? 36 : 96)
                    .allowsHitTesting(false)
            }

            if settingsStore.settings.showInteractionDebug {
                MacDebugOverlay(
                    log: debugLog,
                    engine: engine,
                    infoVisible: infoVisible,
                    alwaysShowInfo: alwaysShowInfo
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .onKeyPress(.escape) {
            debugLog.log("escape")
            if infoVisible && !alwaysShowInfo {
                closeMetadata()
                return .handled
            }
            onClose()
            return .handled
        }
        .onKeyPress(.space) {
            debugLog.log("space → next")
            if !alwaysShowInfo { closeMetadata() }
            Task { await engine.advanceFromRemote() }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            debugLog.log("left → previous")
            if !alwaysShowInfo { closeMetadata() }
            Task { await engine.retreatFromRemote() }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            debugLog.log("right → next")
            if !alwaysShowInfo { closeMetadata() }
            Task { await engine.advanceFromRemote() }
            return .handled
        }
        .onKeyPress(.upArrow) {
            debugLog.log("up → more often")
            Task { await engine.bumpFrequencyUp() }
            return .handled
        }
        .onKeyPress(.downArrow) {
            debugLog.log("down → less often / hide")
            Task { await engine.bumpFrequencyDown() }
            return .handled
        }
        .onAppear {
            if alwaysShowInfo {
                openMetadata()
            }
        }
        .onChange(of: settingsStore.settings.alwaysShowPhotoInfo) { _, enabled in
            Task { @MainActor in
                if enabled || settingsStore.settings.reviewMode {
                    openMetadata()
                } else {
                    closeMetadata()
                }
            }
        }
        .onChange(of: settingsStore.settings.reviewMode) { _, enabled in
            Task { @MainActor in
                if enabled || settingsStore.settings.alwaysShowPhotoInfo {
                    openMetadata()
                } else {
                    closeMetadata()
                }
                await engine.updateSettings(settingsStore.settings)
            }
        }
        .onChange(of: engine.currentPhoto?.id) { _, id in
            // Defer — mutating @Published / @State during the view update is illegal.
            Task { @MainActor in
                debugLog.log("photo → \(id ?? "nil")")
                if alwaysShowInfo {
                    openMetadata()
                } else {
                    closeMetadata()
                }
            }
        }
    }

    private func toggleMetadataFromBackground() {
        debugLog.log("click toggle info")
        if alwaysShowInfo {
            debugLog.log("toggle ignored (always show / review)")
            return
        }
        guard engine.currentImage != nil else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            showMetadata.toggle()
        }
        if showMetadata {
            engine.setInspecting(true)
            Task { await engine.refreshDetailsForCurrentPhoto() }
        } else {
            engine.setInspecting(false)
        }
    }

    private func openMetadata() {
        guard engine.currentPhoto != nil else { return }
        showMetadata = true
        engine.setInspecting(true)
        Task { await engine.refreshDetailsForCurrentPhoto() }
    }

    private func closeMetadata() {
        showMetadata = false
        engine.setInspecting(false)
    }
}

@MainActor
final class MacInteractionDebugLog: ObservableObject {
    @Published private(set) var lines: [String] = []

    func log(_ message: String) {
        let stamp = Self.formatter.string(from: Date())
        let line = "\(stamp)  \(message)"
        // Always hop async so callers inside onChange / view updates don't publish inline.
        Task { @MainActor in
            lines.append(line)
            if lines.count > 12 {
                lines.removeFirst(lines.count - 12)
            }
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

private struct MacDebugOverlay: View {
    @ObservedObject var log: MacInteractionDebugLog
    @ObservedObject var engine: SlideshowEngine
    var infoVisible: Bool
    var alwaysShowInfo: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(verbatim: "DEBUG")
                .font(.caption.bold())
            Text(verbatim: "photo \(engine.currentPhoto?.id ?? "—")")
            Text(verbatim: "info \(infoVisible ? "open" : "closed")\(alwaysShowInfo ? " (always)" : "")")
            Text(verbatim: "freq \(engine.currentPhoto?.resolvedPlaybackFrequency.title ?? "—")")
            Text(verbatim: "inspecting \(engine.isInspecting)  hold \(Int(engine.informationHoldSecondsRemaining))s")
            Text(verbatim: "blocked \(engine.isImageChangeBlockedByInspection)")
            Text(verbatim: "canAdvance \(engine.canAdvance)")
            ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 11, design: .monospaced))
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(Color.black.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
    }
}

private struct BasicInfoBannerView: View {
    let banner: SlideshowEngine.BasicInfoBanner

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let title = banner.title {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let privacyLabel = banner.privacyLabel {
                    Text(privacyLabel)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                if let dateTakenText = banner.dateTakenText {
                    Text(dateTakenText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            if let description = banner.description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            if !banner.albumNames.isEmpty {
                Text(banner.albumNames.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            if let placeName = banner.placeName {
                Text(placeName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.72))
    }
}

private struct PhotoMetadataOverlay: View {
    let photo: FlickrPhoto
    @ObservedObject var engine: SlideshowEngine
    var onRequestWriteReauth: () -> Void
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var isSaving = false
    @State private var newTagText = ""
    @State private var isRefreshingAlbums = false

    private var editingDisabled: Bool {
        isSaving
            || settingsStore.settings.testMode
            || !session.isSignedIn
            || !session.canEditOnFlickr
    }

    private var albumsNotContainingPhoto: [FlickrAlbum] {
        var memberIDs = Set(photo.albumMemberships.map(\.id))
        if let albumId = photo.albumId {
            memberIDs.insert(albumId)
        }
        // Preserve session order (most recently used / promoted first).
        return session.albums.filter {
            !$0.isUploadInbox && !$0.isToDelete && !memberIDs.contains($0.id)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(640, max(420, geo.size.width - 56))
            let panelHeight = max(420, geo.size.height - 40)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Photo info")
                        .font(.headline)
                        .foregroundStyle(.white)

                    ForEach(photo.metadataRows(), id: \.label) { row in
                        HStack(alignment: .top) {
                            Text(row.label)
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(width: 100, alignment: .leading)
                            Text(row.value)
                                .foregroundStyle(.white)
                                .textSelection(.enabled)
                        }
                        .font(.callout)
                    }

                    Divider().background(Color.white.opacity(0.25))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Edit on Flickr")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))

                        HStack(alignment: .center, spacing: 10) {
                            Text("Privacy")
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(width: 100, alignment: .leading)
                            Picker(
                                "Privacy",
                                selection: Binding(
                                    get: { photo.exactPrivacyLevel },
                                    set: { level in
                                        Task { await setPrivacy(level) }
                                    }
                                )
                            ) {
                                ForEach(PrivacyLevel.allCases) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            .disabled(editingDisabled)
                        }
                        .font(.callout)

                        albumEditor(availableHeight: panelHeight)
                        tagEditor

                        if settingsStore.settings.testMode {
                            Text("Turn off test mode to edit on Flickr.")
                                .font(.caption2)
                                .foregroundStyle(.orange.opacity(0.9))
                        } else if !session.isSignedIn {
                            Text("Sign in with write access to edit.")
                                .font(.caption2)
                                .foregroundStyle(.orange.opacity(0.9))
                        } else if session.oauthPermission == .read {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Flickr login is read-only. Album/privacy/tag edits need write access.")
                                    .font(.caption)
                                    .foregroundStyle(.orange.opacity(0.95))
                                Button("Sign out to re-authorize with write…") {
                                    onRequestWriteReauth()
                                }
                                .font(.caption)
                            }
                        }
                    }

                    Text(settingsStore.settings.reviewMode
                         ? "Review mode · ← previous · → / Space next · ↑ more often · ↓ less often · Esc exits"
                         : "Click outside toggles · ← previous · → next · ↑ more often · ↓ less often · ↓↓ hide")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.top, 4)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: panelWidth, height: panelHeight, alignment: .topLeading)
            .background(.black.opacity(0.78))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(true)
        .task {
            await ensureAlbumsLoaded()
            // Refresh memberships so Add list matches Flickr (avoids “already in set”).
            await engine.refreshAlbumMembershipsForCurrentPhoto()
        }
    }

    private func albumEditor(availableHeight: CGFloat) -> some View {
        let membershipHeight = max(100, min(220, availableHeight * 0.18))
        let addHeight = max(140, min(320, availableHeight * 0.28))

        return VStack(alignment: .leading, spacing: 8) {
            Text("Albums")
                .foregroundStyle(.white.opacity(0.65))

            Text("Remove from album")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
            List {
                if displayedMemberships.isEmpty {
                    Text("Not in any album")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(displayedMemberships, id: \.id) { membership in
                        Button {
                            Task { await removeFromAlbum(membership) }
                        } label: {
                            Text(membership.title.isEmpty ? membership.id : membership.title)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(editingDisabled)
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: membershipHeight, idealHeight: membershipHeight, maxHeight: membershipHeight)

            Text("Add to album (most recently used first)")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
            List {
                if session.albums.isEmpty {
                    Text(isRefreshingAlbums ? "Loading albums…" : "No albums loaded — refresh below.")
                        .foregroundStyle(.secondary)
                } else if albumsNotContainingPhoto.isEmpty {
                    Text("Already in every loaded album.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(albumsNotContainingPhoto) { album in
                        Button {
                            Task { await addToAlbum(album) }
                        } label: {
                            Text(album.title)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(editingDisabled)
                    }
                }
                Button(isRefreshingAlbums ? "Refreshing…" : "Refresh album list") {
                    Task { await refreshAlbums() }
                }
                .disabled(editingDisabled || isRefreshingAlbums || settingsStore.settings.testMode)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: addHeight, idealHeight: addHeight, maxHeight: addHeight)
            .disabled(editingDisabled && !session.albums.isEmpty)

            Button("Delete → \(FlickrAlbum.toDeleteTitle)") {
                Task { await markForDeletion() }
            }
            .disabled(editingDisabled)
            Text("Creates “\(FlickrAlbum.toDeleteTitle)” if needed, files this photo there, and sets it completely private.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    private var tagEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tags")
                .foregroundStyle(.white.opacity(0.65))
            List {
                if editableTags.isEmpty {
                    Text(photo.tags.isEmpty ? "No tags" : "Loading tag ids…")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(editableTags) { tag in
                        HStack {
                            Text(tag.isMachineTag ? "\(tag.raw) (machine)" : tag.raw)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Button("Remove") {
                                Task { await removeTag(tag) }
                            }
                            .disabled(editingDisabled)
                        }
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 72, maxHeight: 160)

            HStack(spacing: 8) {
                TextField("Add tag", text: $newTagText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit {
                        Task { await addTagsFromField() }
                    }
                Button("Add") {
                    Task { await addTagsFromField() }
                }
                .disabled(
                    editingDisabled
                        || newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
            Text("Separate multiple tags with commas. Multi-word tags are fine.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    private var displayedMemberships: [PhotoAlbumMembership] {
        let members: [PhotoAlbumMembership]
        if !photo.albumMemberships.isEmpty {
            members = photo.albumMemberships
        } else if let albumId = photo.albumId {
            members = [PhotoAlbumMembership(id: albumId, title: photo.albumTitle ?? albumId)]
        } else {
            members = []
        }
        // Prefer the same recency order as the Add list (newly used albums first).
        let rank = Dictionary(uniqueKeysWithValues: session.albums.enumerated().map { ($0.element.id, $0.offset) })
        return members.sorted {
            let lhs = rank[$0.id] ?? Int.max
            let rhs = rank[$1.id] ?? Int.max
            if lhs != rhs { return lhs < rhs }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private var editableTags: [PhotoTag] {
        photo.tagDetails.sorted {
            $0.raw.localizedCaseInsensitiveCompare($1.raw) == .orderedAscending
        }
    }

    private func ensureAlbumsLoaded() async {
        guard session.isSignedIn, !settingsStore.settings.testMode else { return }
        if session.albums.isEmpty {
            await refreshAlbums()
        }
    }

    private func refreshAlbums() async {
        guard !isRefreshingAlbums else { return }
        isRefreshingAlbums = true
        defer { isRefreshingAlbums = false }
        await session.refreshAlbums()
    }

    private func setPrivacy(_ level: PrivacyLevel) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.setCurrentPhotoPrivacy(level)
    }

    private func addToAlbum(_ album: FlickrAlbum) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.addCurrentPhotoToAlbum(album)
        await session.promoteAlbumToTop(album)
    }

    private func removeFromAlbum(_ membership: PhotoAlbumMembership) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.removeCurrentPhotoFromAlbum(albumID: membership.id, title: membership.title)
    }

    private func markForDeletion() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.markCurrentPhotoForDeletion()
        await session.reloadAlbumsFromStore()
    }

    private func addTagsFromField() async {
        let raw = newTagText
        let parts = raw
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.addTagsToCurrentPhoto(parts)
        newTagText = ""
    }

    private func removeTag(_ tag: PhotoTag) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await engine.removeTagFromCurrentPhoto(tag)
    }
}
