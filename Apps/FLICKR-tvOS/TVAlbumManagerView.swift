import SwiftUI
import UIKit
import FlickrKit

/// Album add/remove + privacy for the current slideshow photo.
/// Opened only from a physical game controller (not Siri Remote / Play-Pause).
/// Albums (Add) on the left; Privacy / Remove / Delete on the right.
/// Uses ScrollView (not List) so tvOS scrolling doesn’t trip ListTableViewCell focus recursion.
struct TVAlbumManagerView: View {
    @ObservedObject var engine: SlideshowEngine
    /// Menu / dismiss without advancing.
    var onClose: () -> Void
    /// Done — advance to the next photo (edit mode stays open when a controller is connected).
    var onDone: () -> Void

    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var isBusy = false
    @State private var statusMessage: String?
    @State private var isRefreshingAlbums = false
    @State private var privacySelection: PrivacyLevel = .friendsAndFamily
    @State private var navigationPath = NavigationPath()
    /// Snapshot list data so engine banner/hint publishes don't rebuild rows.
    @State private var photoID: String?
    @State private var albumsToAdd: [FlickrAlbum] = []
    @State private var memberships: [PhotoAlbumMembership] = []
    @State private var addColumnWidth: CGFloat = 280
    @State private var removeColumnWidth: CGFloat = 240
    /// Bumped only when the displayed photo changes — remounts Add so focus starts there.
    @State private var addListFocusGeneration = 0
    /// Last album assigned via Add — restored as the focused Add row after Done advances.
    @State private var lastSelectedAlbumID: String?
    @FocusState private var focusedControl: FocusTarget?

    private enum AlbumRoute: Hashable {
        case privacy
    }

    private enum FocusTarget: Hashable {
        case done
        case album(String)
    }

    private var editingDisabled: Bool {
        isBusy
            || settingsStore.settings.testMode
            || !session.isSignedIn
            || !session.canEditOnFlickr
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 24) {
                    AlbumReviewBasicInfoBarObserving(engine: engine)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    // In-content Done — toolbar items are often unreachable from focusSection columns on tvOS.
                    Button {
                        onDone()
                    } label: {
                        Text("Done")
                            .font(.headline)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .focused($focusedControl, equals: .done)
                    .disabled(isBusy)
                    .focusSection()
                }
                .padding(.horizontal, 48)
                .padding(.top, 0)
                .padding(.bottom, 8)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 48)
                        .padding(.bottom, 8)
                }

                HStack(alignment: .top, spacing: 0) {
                    leftColumn
                        .frame(width: addColumnWidth + 64, alignment: .leading)
                        .focusSection()

                    Spacer(minLength: 120)

                    rightColumn
                        .frame(width: removeColumnWidth + 64, alignment: .trailing)
                        .focusSection()
                }
                .padding(.horizontal, 48)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AlbumRoute.self) { route in
                switch route {
                case .privacy:
                    privacyPickerList
                }
            }
            .task(id: engine.currentPhoto?.id) {
                if !navigationPath.isEmpty {
                    navigationPath = NavigationPath()
                }
                focusedControl = nil
                // Cache-first paint + focus, then soft network refresh.
                syncPrivacyFromPhoto()
                captureListSnapshots()
                addListFocusGeneration &+= 1
                await focusLastSelectedAlbumIfPossible()
                await reloadListStateFromNetwork()
            }
            .onChange(of: engine.currentPhoto?.exactPrivacyLevel) { _, _ in
                syncPrivacyFromPhoto()
            }
            .onDisappear {
                engine.endAlbumReviewBasicInfo()
            }
        }
        .onExitCommand {
            if !navigationPath.isEmpty {
                navigationPath.removeLast()
            } else {
                onClose()
            }
        }
    }

    private var leftColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if settingsStore.settings.testMode {
                        columnNote("Turn off test mode to edit on Flickr.", warning: true)
                    } else if !session.isSignedIn {
                        columnNote("Sign in with write access to manage albums and privacy.", warning: true)
                    } else if session.oauthPermission == .read {
                        columnNote(
                            "Signed in with read-only access. Sign out and sign in again, approving write access.",
                            warning: true
                        )
                    }

                    columnHeader("Add to album")
                    if session.albums.isEmpty {
                        columnNote(
                            isRefreshingAlbums ? "Loading albums…" : "No albums loaded — refresh below."
                        )
                    } else if albumsToAdd.isEmpty {
                        columnNote("Already in every loaded album.")
                    } else {
                        ForEach(albumsToAdd) { album in
                            Button {
                                Task { await addToAlbum(album) }
                            } label: {
                                Text(album.title)
                                    .lineLimit(1)
                                    .frame(width: addColumnWidth, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .disabled(editingDisabled)
                            .focused($focusedControl, equals: .album(album.id))
                            .id(album.id)
                        }
                    }

                    Button {
                        Task { await refreshAlbums() }
                    } label: {
                        Text(isRefreshingAlbums ? "Refreshing…" : "Refresh album list")
                            .frame(width: addColumnWidth, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(isRefreshingAlbums || !session.isSignedIn || settingsStore.settings.testMode)

                    Text("Y toggles this panel · Menu back · Done next photo · Right for Privacy / Remove · Family/Friends/Private specials · other albums → public · optional move-out of Library album in Settings")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: addColumnWidth, alignment: .leading)
                        .padding(.top, 8)
                }
                .padding(.vertical, 8)
            }
            .onChange(of: focusedControl) { _, target in
                guard case .album(let albumID) = target else { return }
                withAnimation {
                    proxy.scrollTo(albumID, anchor: .center)
                }
            }
        }
        .id("add-\(photoID ?? "none")-\(addListFocusGeneration)")
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var rightColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                columnHeader("Privacy")
                NavigationLink(value: AlbumRoute.privacy) {
                    HStack {
                        Text("Privacy")
                        Spacer()
                        Text(privacySelection.title)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(width: removeColumnWidth, alignment: .leading)
                }
                .disabled(editingDisabled || photoID == nil)

                columnHeader("Remove from album")
                if memberships.isEmpty {
                    columnNote("Not in any album")
                } else {
                    ForEach(memberships, id: \.id) { membership in
                        Button {
                            Task { await removeFromAlbum(membership) }
                        } label: {
                            Text(membershipDisplayTitle(membership))
                                .lineLimit(1)
                                .frame(width: removeColumnWidth, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .disabled(editingDisabled)
                    }
                }

                columnHeader("Delete")
                Button(role: .destructive) {
                    Task { await deletePhoto() }
                } label: {
                    Text("Delete → \(FlickrAlbum.toDeleteTitle)")
                        .frame(width: removeColumnWidth, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(editingDisabled || photoID == nil)

                Text("Moves the photo into “\(FlickrAlbum.toDeleteTitle)” (creates the album if needed) and sets it completely private.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(width: removeColumnWidth, alignment: .leading)
                    .padding(.top, 8)
            }
            .padding(.vertical, 8)
        }
        .id("remove-\(photoID ?? "none")")
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func columnHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func columnNote(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .foregroundStyle(warning ? .orange : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func widthFittingAlbumLabels(_ labels: [String]) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let longest = labels
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 160
        return min(700, max(200, ceil(longest) + 40))
    }

    private var privacyPickerList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(PrivacyLevel.allCases) { level in
                    Button {
                        guard privacySelection != level else { return }
                        privacySelection = level
                        Task { await setPrivacy(level) }
                    } label: {
                        HStack {
                            Text(level.title)
                            Spacer()
                            if privacySelection == level {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: 700, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(editingDisabled || privacySelection == level)
                }
            }
            .padding(48)
        }
        .navigationTitle("Privacy")
        .toolbar(.visible, for: .navigationBar)
    }

    private func syncPrivacyFromPhoto() {
        guard let photo = engine.currentPhoto else { return }
        let level = photo.exactPrivacyLevel
        if privacySelection != level {
            privacySelection = level
        }
    }

    private func membershipDisplayTitle(_ membership: PhotoAlbumMembership) -> String {
        membership.title.isEmpty ? membership.id : membership.title
    }

    private func reloadListStateFromNetwork() async {
        let photoIDAtStart = engine.currentPhoto?.id
        await refreshAlbumsIfNeeded()
        // Soft refresh: skip network when memberships are already cached (Done path).
        await engine.refreshAlbumMembershipsForCurrentPhoto(force: false)
        await engine.refreshBasicInfoForAlbumReview()
        guard engine.currentPhoto?.id == photoIDAtStart else { return }
        syncPrivacyFromPhoto()
        captureListSnapshots()
    }

    private func captureListSnapshots() {
        let photo = engine.currentPhoto
        photoID = photo?.id
        memberships = {
            guard let photo else { return [] }
            if !photo.albumMemberships.isEmpty {
                return photo.albumMemberships.sorted {
                    $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
            if let albumId = photo.albumId {
                return [PhotoAlbumMembership(id: albumId, title: photo.albumTitle ?? albumId)]
            }
            return []
        }()
        albumsToAdd = {
            guard let photo else {
                return session.albums.filter { !$0.isUploadInbox && !$0.isToDelete }
            }
            var memberIDs = Set(photo.albumMemberships.map(\.id))
            if let albumId = photo.albumId {
                memberIDs.insert(albumId)
            }
            return session.albums.filter {
                !$0.isUploadInbox && !$0.isToDelete && !memberIDs.contains($0.id)
            }
        }()

        var addLabels = albumsToAdd.map(\.title)
        addLabels.append(isRefreshingAlbums ? "Refreshing…" : "Refresh album list")
        addLabels.append("Not in any album")
        addLabels.append("Already in every loaded album.")
        addLabels.append("No albums loaded — refresh below.")
        if let photo {
            addLabels.append(photo.displayTitle ?? photo.id)
        }
        addColumnWidth = Self.widthFittingAlbumLabels(addLabels)

        var removeLabels = memberships.map(membershipDisplayTitle)
        removeLabels.append("Not in any album")
        removeLabels.append("Remove from album")
        removeLabels.append(contentsOf: PrivacyLevel.allCases.map(\.title))
        removeColumnWidth = Self.widthFittingAlbumLabels(removeLabels)
    }

    private func refreshAlbumsIfNeeded() async {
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
        statusMessage = session.authStatus
        captureListSnapshots()
    }

    private func setPrivacy(_ level: PrivacyLevel) async {
        guard !isBusy else { return }
        guard let photo = engine.currentPhoto, photo.exactPrivacyLevel != level else { return }
        isBusy = true
        defer { isBusy = false }
        statusMessage = "Setting privacy…"
        await engine.setCurrentPhotoPrivacy(level)
        await engine.refreshBasicInfoForAlbumReview()
        syncPrivacyFromPhoto()
        statusMessage = engine.actionHint ?? engine.statusMessage ?? "Privacy → \(level.title)"
    }

    private func addToAlbum(_ album: FlickrAlbum) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        statusMessage = "Adding to \(album.title)…"
        lastSelectedAlbumID = album.id
        // Clear before the row disappears from Add — avoids focus-on-removed-item crashes.
        focusedControl = nil
        await engine.addCurrentPhotoToAlbum(album)
        await session.promoteAlbumToTop(album)
        await engine.refreshBasicInfoForAlbumReview()
        syncPrivacyFromPhoto()
        captureListSnapshots()
        statusMessage = engine.actionHint ?? engine.statusMessage ?? "Added to \(album.title)"
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        focusedControl = .done
    }

    /// After Done advances, put focus back on the album just used (if this photo can still join it).
    private func focusLastSelectedAlbumIfPossible() async {
        guard let albumID = lastSelectedAlbumID,
              albumsToAdd.contains(where: { $0.id == albumID }) else {
            return
        }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 80_000_000)
        focusedControl = .album(albumID)
    }

    private func removeFromAlbum(_ membership: PhotoAlbumMembership) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let title = membershipDisplayTitle(membership)
        statusMessage = "Removing from \(title)…"
        await engine.removeCurrentPhotoFromAlbum(albumID: membership.id, title: membership.title)
        await engine.refreshBasicInfoForAlbumReview()
        captureListSnapshots()
        statusMessage = engine.actionHint ?? engine.statusMessage ?? "Removed from \(title)"
    }

    private func deletePhoto() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        statusMessage = "Moving to \(FlickrAlbum.toDeleteTitle)…"
        await engine.markCurrentPhotoForDeletion()
        await session.reloadAlbumsFromStore()
        syncPrivacyFromPhoto()
        statusMessage = engine.actionHint ?? engine.statusMessage
            ?? "Moved to \(FlickrAlbum.toDeleteTitle) · private"
    }
}

/// Observes the engine alone so basic-info updates don't rebuild album rows.
private struct AlbumReviewBasicInfoBarObserving: View {
    @ObservedObject var engine: SlideshowEngine

    var body: some View {
        AlbumReviewBasicInfoBar(banner: reviewBanner)
    }

    private var reviewBanner: SlideshowEngine.BasicInfoBanner? {
        if let banner = engine.basicInfoBanner, banner.photoID == engine.currentPhoto?.id {
            return banner
        }
        guard let photo = engine.currentPhoto else { return nil }
        let formatter = FlickrPhoto.defaultMetadataDateFormatter
        return SlideshowEngine.BasicInfoBanner(
            photoID: photo.id,
            title: photo.displayTitle,
            description: photo.trimmedDescription,
            dateTakenText: photo.dateTaken.map { formatter.string(from: $0) },
            placeName: photo.placeName,
            albumNames: photo.albumDisplayNames,
            privacyLabel: photo.isPublic ? nil : photo.privacyLabel
        )
    }
}

private struct AlbumReviewBasicInfoBar: View {
    let banner: SlideshowEngine.BasicInfoBanner?

    var body: some View {
        Group {
            if let banner {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        if let title = banner.title {
                            Text(title)
                                .font(.headline)
                                .lineLimit(1)
                        } else {
                            Text("Untitled")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        if let privacyLabel = banner.privacyLabel {
                            Text(privacyLabel)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let dateTakenText = banner.dateTakenText {
                            Text(dateTakenText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let description = banner.description {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if !banner.albumNames.isEmpty {
                        Text(banner.albumNames.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let placeName = banner.placeName {
                        Text(placeName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
